from datetime import datetime, timezone
from sqlalchemy import String, Integer, Float, DateTime, ForeignKey, Table, Column, Index
from sqlalchemy.orm import Mapped, mapped_column, relationship
from .db import Base


def utcnow():
    return datetime.now(timezone.utc)


user_devices = Table(
    "user_devices",
    Base.metadata,
    Column("user_id", ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
    Column("device_id", ForeignKey("devices.id", ondelete="CASCADE"), primary_key=True),
)


class User(Base):
    __tablename__ = "users"
    id: Mapped[int] = mapped_column(Integer, primary_key=True)
    username: Mapped[str] = mapped_column(String(64), unique=True, index=True)
    password_hash: Mapped[str] = mapped_column(String(128))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    devices: Mapped[list["Device"]] = relationship(secondary=user_devices, back_populates="users")


class Device(Base):
    __tablename__ = "devices"
    id: Mapped[str] = mapped_column(String(32), primary_key=True)          # e.g. "wq-3f9a1c2b"
    name: Mapped[str] = mapped_column(String(100), default="")
    key_hash: Mapped[str] = mapped_column(String(64))                      # sha256 of the device secret
    # sha256 of the one-time claim code the board shows over Bluetooth after PIN pairing;
    # the app sends it to /devices/claim to link the board to the signed-in user.
    claim_code_hash: Mapped[str | None] = mapped_column(String(64), nullable=True)
    frequency_count: Mapped[int] = mapped_column(Integer, default=24)     # transmissions per day
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    last_seen: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    users: Mapped[list[User]] = relationship(secondary=user_devices, back_populates="devices")


class Reading(Base):
    __tablename__ = "readings"
    id: Mapped[int] = mapped_column(Integer, primary_key=True)
    device_id: Mapped[str] = mapped_column(ForeignKey("devices.id", ondelete="CASCADE"))
    measured_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))   # board's clock
    received_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    ph: Mapped[float | None] = mapped_column(Float, nullable=True)
    orp: Mapped[float | None] = mapped_column(Float, nullable=True)
    dissolved_oxygen: Mapped[float | None] = mapped_column(Float, nullable=True)
    oxygen_saturation: Mapped[float | None] = mapped_column(Float, nullable=True)
    temperature: Mapped[float | None] = mapped_column(Float, nullable=True)
    tds: Mapped[float | None] = mapped_column(Float, nullable=True)
    turbidity: Mapped[float | None] = mapped_column(Float, nullable=True)
    transmission_index: Mapped[int | None] = mapped_column(Integer, nullable=True)

    __table_args__ = (Index("ix_readings_device_time", "device_id", "measured_at"),)
