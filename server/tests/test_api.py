import os
import tempfile
import time

os.environ["WQ_DATABASE_URL"] = "sqlite:///" + os.path.join(tempfile.mkdtemp(), "test.db")
os.environ["WQ_JWT_SECRET"] = "test-secret-test-secret-test-secret-1234"
ADMIN = "a" * 40
os.environ["WQ_ADMIN_TOKEN"] = ADMIN

import pytest
from fastapi.testclient import TestClient

import manage
from app.main import app

DEV_ID, DEV_KEY = "wq-test0001", "k" * 43


@pytest.fixture(scope="module")
def client():
    with TestClient(app) as c:
        manage.main(["create-user", "alice", "--password", "alice-password"])
        manage.main(["create-user", "bob", "--password", "bob-password1"])
        manage.main(["add-device", DEV_ID, DEV_KEY, "--name", "Tank 1", "--owner", "alice"])
        yield c


def login(client, user, pw):
    r = client.post("/api/v1/auth/login", data={"username": user, "password": pw})
    return r


def auth(client, user, pw):
    return {"Authorization": "Bearer " + login(client, user, pw).json()["access_token"]}


DEV_HEADERS = {"X-Device-Id": DEV_ID, "X-Device-Key": DEV_KEY}


def test_device_auth_required(client):
    assert client.get("/api/v1/device/schedule").status_code == 422          # missing headers
    bad = {"X-Device-Id": DEV_ID, "X-Device-Key": "wrong"}
    assert client.get("/api/v1/device/schedule", headers=bad).status_code == 401


def test_device_schedule_and_post(client):
    r = client.get("/api/v1/device/schedule", headers=DEV_HEADERS)
    assert r.status_code == 200 and r.json() == {"frequency_count": 24, "frequency_duration": "Day"}

    body = {"timestamp": int(time.time()), "ph": 7.1, "orp": 250, "dissolved_oxygen": 6.5,
            "oxygen_saturation": 85.0, "temperature": 26.4, "transmission_index": 3}
    r = client.post("/api/v1/device/readings", json=body, headers=DEV_HEADERS)
    assert r.status_code == 201


def test_login(client):
    assert login(client, "alice", "nope-nope").status_code == 401
    assert login(client, "alice", "alice-password").status_code == 200


def test_user_reads_own_device(client):
    h = auth(client, "alice", "alice-password")
    devs = client.get("/api/v1/devices", headers=h).json()
    assert [d["id"] for d in devs] == [DEV_ID]
    latest = client.get(f"/api/v1/devices/{DEV_ID}/readings/latest", headers=h).json()
    assert latest["ph"] == 7.1 and latest["tds"] is None
    assert len(client.get(f"/api/v1/devices/{DEV_ID}/readings", headers=h).json()) == 1


def test_other_user_cannot_see_device(client):
    h = auth(client, "bob", "bob-password1")
    assert client.get("/api/v1/devices", headers=h).json() == []
    assert client.get(f"/api/v1/devices/{DEV_ID}/readings", headers=h).status_code == 404


def test_set_schedule(client):
    h = auth(client, "alice", "alice-password")
    assert client.put(f"/api/v1/devices/{DEV_ID}/schedule", json={"frequency_count": 0}, headers=h).status_code == 422
    r = client.put(f"/api/v1/devices/{DEV_ID}/schedule", json={"frequency_count": 96}, headers=h)
    assert r.json()["frequency_count"] == 96
    assert client.get("/api/v1/device/schedule", headers=DEV_HEADERS).json()["frequency_count"] == 96


def test_admin_api(client):
    bad = {"X-Admin-Token": "x" * 40}
    assert client.post("/api/v1/admin/users", json={"username": "carol", "password": "carol-pass1"},
                       headers=bad).status_code == 403
    h = {"X-Admin-Token": ADMIN}
    assert client.post("/api/v1/admin/users", json={"username": "carol", "password": "carol-pass1"},
                       headers=h).status_code == 201
    r = client.post("/api/v1/admin/devices", json={"device_id": "wq-remote01", "key": "z" * 43, "owner": "carol"},
                    headers=h)
    assert r.status_code == 201
    hc = auth(client, "carol", "carol-pass1")
    assert [d["id"] for d in client.get("/api/v1/devices", headers=hc).json()] == ["wq-remote01"]
    assert client.get("/api/v1/device/schedule",
                      headers={"X-Device-Id": "wq-remote01", "X-Device-Key": "z" * 43}).status_code == 200


def test_database_url_normalization():
    from app.db import normalize_url
    neon = "postgresql://u:p@ep-x.ap-southeast-1.aws.neon.tech/neondb?sslmode=require&channel_binding=require"
    assert normalize_url(neon) == neon.replace("postgresql://", "postgresql+psycopg://", 1)
    assert normalize_url("postgres://u:p@h/db").startswith("postgresql+psycopg://")
    assert normalize_url("sqlite:///./x.db") == "sqlite:///./x.db"


def test_no_token(client):
    assert client.get("/api/v1/devices").status_code == 401
    assert client.get("/api/v1/devices", headers={"Authorization": "Bearer garbage"}).status_code == 401
