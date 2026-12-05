import hmac
import os
from contextlib import asynccontextmanager
from datetime import datetime, timezone

from fastapi import Depends, FastAPI, HTTPException, Query, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.security import OAuth2PasswordRequestForm
from sqlalchemy import select
from sqlalchemy.orm import Session

from .db import get_db, init_db
from .models import Device, Reading, User
from .schemas import (DeviceClaim, DeviceCreate, DeviceOut, DeviceRename, ReadingIn, ReadingOut, ScheduleIn, ScheduleOut, Token,
                      UserCreate)
from .security import (create_token, current_device, current_user, hash_device_key, hash_password,
                       require_admin, verify_password)


@asynccontextmanager
async def lifespan(app: FastAPI):
    init_db()
    yield


app = FastAPI(title="Water Quality API", version="1.0", lifespan=lifespan)

# Browsers may call the API only from these origins (the web flasher in flasher/).
# Comma-separated; the boards and the mobile app are not browsers and are unaffected.
CORS_ORIGINS = [o.strip() for o in os.environ.get(
    "WQ_CORS_ORIGINS", "http://localhost:5173,http://127.0.0.1:5173").split(",") if o.strip()]
app.add_middleware(CORSMiddleware, allow_origins=CORS_ORIGINS, allow_methods=["GET", "POST"],
                   allow_headers=["Content-Type", "X-Admin-Token"])


@app.get("/health")
def health():
    return {"status": "ok"}


# ------------------------------------------------------------------
#  Board endpoints  (auth: X-Device-Id + X-Device-Key headers)
# ------------------------------------------------------------------
@app.post("/api/v1/device/readings", status_code=status.HTTP_201_CREATED)
def post_reading(body: ReadingIn, device: Device = Depends(current_device), db: Session = Depends(get_db)):
    now = datetime.now(timezone.utc)
    reading = Reading(
        device_id=device.id,
        measured_at=datetime.fromtimestamp(body.timestamp, tz=timezone.utc),
        received_at=now,
        **body.model_dump(exclude={"timestamp"}),
    )
    device.last_seen = now
    db.add(reading)
    db.commit()
    return {"id": reading.id}


@app.get("/api/v1/device/schedule", response_model=ScheduleOut)
def get_schedule(device: Device = Depends(current_device)):
    return ScheduleOut(frequency_count=device.frequency_count)


# ------------------------------------------------------------------
#  App endpoints  (auth: JWT bearer token from /auth/login)
# ------------------------------------------------------------------
@app.post("/api/v1/auth/login", response_model=Token)
def login(form: OAuth2PasswordRequestForm = Depends(), db: Session = Depends(get_db)):
    user = db.scalar(select(User).where(User.username == form.username))
    if user is None or not verify_password(form.password, user.password_hash):
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Wrong username or password")
    return Token(access_token=create_token(user))


def _owned_device(device_id: str, user: User, db: Session) -> Device:
    device = db.get(Device, device_id)
    if device is None or user not in device.users:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Device not found")
    return device


@app.get("/api/v1/devices", response_model=list[DeviceOut])
def list_devices(user: User = Depends(current_user)):
    return user.devices


@app.post("/api/v1/devices/claim", response_model=DeviceOut)
def claim_device(body: DeviceClaim, user: User = Depends(current_user), db: Session = Depends(get_db)):
    """Link a board to the signed-in user. The claim code comes from the board itself, over
    the encrypted Bluetooth link, so only someone holding the board can claim it."""
    device = db.get(Device, body.device_id)
    if (device is None or device.claim_code_hash is None
            or not hmac.compare_digest(device.claim_code_hash, hash_device_key(body.claim_code))):
        raise HTTPException(status.HTTP_403_FORBIDDEN, "Unknown board or wrong claim code")
    if device.users and user not in device.users:
        raise HTTPException(status.HTTP_409_CONFLICT,
                            "This board already belongs to another account. Ask its owner to remove it first.")
    if user not in device.users:
        device.users.append(user)
    if body.name.strip():
        device.name = body.name.strip()
    db.commit()
    return device


@app.patch("/api/v1/devices/{device_id}", response_model=DeviceOut)
def rename_device(device_id: str, body: DeviceRename,
                  user: User = Depends(current_user), db: Session = Depends(get_db)):
    device = _owned_device(device_id, user, db)
    device.name = body.name.strip()
    db.commit()
    return device


@app.delete("/api/v1/devices/{device_id}", status_code=status.HTTP_204_NO_CONTENT)
def remove_device(device_id: str, user: User = Depends(current_user), db: Session = Depends(get_db)):
    """Unlink the board from this account (its readings stay); it can then be claimed again."""
    device = _owned_device(device_id, user, db)
    device.users.remove(user)
    db.commit()


@app.get("/api/v1/devices/{device_id}/readings", response_model=list[ReadingOut])
def list_readings(device_id: str,
                  limit: int = Query(100, ge=1, le=5000),
                  since: datetime | None = None,
                  user: User = Depends(current_user), db: Session = Depends(get_db)):
    _owned_device(device_id, user, db)
    q = select(Reading).where(Reading.device_id == device_id)
    if since is not None:
        q = q.where(Reading.measured_at >= since)
    q = q.order_by(Reading.measured_at.desc()).limit(limit)
    return db.scalars(q).all()


@app.get("/api/v1/devices/{device_id}/readings/latest", response_model=ReadingOut)
def latest_reading(device_id: str, user: User = Depends(current_user), db: Session = Depends(get_db)):
    _owned_device(device_id, user, db)
    reading = db.scalar(select(Reading).where(Reading.device_id == device_id)
                        .order_by(Reading.measured_at.desc()).limit(1))
    if reading is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No readings yet")
    return reading


# ------------------------------------------------------------------
#  Admin endpoints  (auth: X-Admin-Token header == WQ_ADMIN_TOKEN env var)
#  Used by tools/provision.py when the server has no shell (e.g. Render).
# ------------------------------------------------------------------
@app.post("/api/v1/admin/users", status_code=status.HTTP_201_CREATED, dependencies=[Depends(require_admin)])
def admin_create_user(body: UserCreate, db: Session = Depends(get_db)):
    if db.scalar(select(User).where(User.username == body.username)):
        raise HTTPException(status.HTTP_409_CONFLICT, "User exists")
    db.add(User(username=body.username, password_hash=hash_password(body.password)))
    db.commit()
    return {"username": body.username}


@app.post("/api/v1/admin/devices", status_code=status.HTTP_201_CREATED, dependencies=[Depends(require_admin)])
def admin_add_device(body: DeviceCreate, db: Session = Depends(get_db)):
    if db.get(Device, body.device_id):
        raise HTTPException(status.HTTP_409_CONFLICT, "Device exists")
    device = Device(id=body.device_id, name=body.name or body.device_id, key_hash=hash_device_key(body.key),
                    claim_code_hash=hash_device_key(body.claim_code) if body.claim_code else None)
    if body.owner:
        owner = db.scalar(select(User).where(User.username == body.owner))
        if owner is None:
            raise HTTPException(status.HTTP_404_NOT_FOUND, "Owner not found")
        device.users.append(owner)
    db.add(device)
    db.commit()
    return {"device_id": device.id}


@app.put("/api/v1/devices/{device_id}/schedule", response_model=ScheduleOut)
def set_schedule(device_id: str, body: ScheduleIn,
                 user: User = Depends(current_user), db: Session = Depends(get_db)):
    device = _owned_device(device_id, user, db)
    device.frequency_count = body.frequency_count
    db.commit()
    return ScheduleOut(frequency_count=device.frequency_count)
