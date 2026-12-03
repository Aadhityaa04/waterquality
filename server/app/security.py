import hashlib
import hmac
import os
import secrets
from datetime import datetime, timedelta, timezone

import bcrypt
import jwt
from fastapi import Depends, Header, HTTPException, status
from fastapi.security import OAuth2PasswordBearer
from sqlalchemy.orm import Session

from .db import get_db
from .models import Device, User

# Set WQ_JWT_SECRET in production. A random one is generated per process otherwise
# (tokens then stop working after a restart).
JWT_SECRET = os.environ.get("WQ_JWT_SECRET") or secrets.token_urlsafe(48)
JWT_ALG = "HS256"
JWT_TTL = timedelta(hours=int(os.environ.get("WQ_JWT_TTL_HOURS", "24")))

oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/api/v1/auth/login")


# ---------- users ----------
def hash_password(password: str) -> str:
    return bcrypt.hashpw(password.encode(), bcrypt.gensalt()).decode()


def verify_password(password: str, password_hash: str) -> bool:
    try:
        return bcrypt.checkpw(password.encode(), password_hash.encode())
    except ValueError:
        return False


def create_token(user: User) -> str:
    now = datetime.now(timezone.utc)
    return jwt.encode({"sub": str(user.id), "iat": now, "exp": now + JWT_TTL}, JWT_SECRET, algorithm=JWT_ALG)


def current_user(token: str = Depends(oauth2_scheme), db: Session = Depends(get_db)) -> User:
    unauthorized = HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid or expired token",
                                 headers={"WWW-Authenticate": "Bearer"})
    try:
        payload = jwt.decode(token, JWT_SECRET, algorithms=[JWT_ALG])
        user = db.get(User, int(payload["sub"]))
    except (jwt.PyJWTError, KeyError, ValueError):
        raise unauthorized
    if user is None:
        raise unauthorized
    return user


# ---------- admin ----------
ADMIN_TOKEN = os.environ.get("WQ_ADMIN_TOKEN", "")


def require_admin(x_admin_token: str = Header(...)):
    # Admin API is disabled unless WQ_ADMIN_TOKEN is set (min 32 chars).
    if len(ADMIN_TOKEN) < 32 or not hmac.compare_digest(x_admin_token, ADMIN_TOKEN):
        raise HTTPException(status.HTTP_403_FORBIDDEN, "Admin access denied")


# ---------- devices ----------
def hash_device_key(key: str) -> str:
    return hashlib.sha256(key.encode()).hexdigest()


def current_device(x_device_id: str = Header(...), x_device_key: str = Header(...),
                   db: Session = Depends(get_db)) -> Device:
    device = db.get(Device, x_device_id)
    if device is None or not hmac.compare_digest(device.key_hash, hash_device_key(x_device_key)):
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Unknown device or wrong key")
    return device
