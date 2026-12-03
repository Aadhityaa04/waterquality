from datetime import datetime
from pydantic import BaseModel, ConfigDict, Field


class Token(BaseModel):
    access_token: str
    token_type: str = "bearer"


class ReadingIn(BaseModel):
    timestamp: int = Field(..., description="Unix seconds from the board's clock")
    ph: float | None = None
    orp: float | None = None
    dissolved_oxygen: float | None = None
    oxygen_saturation: float | None = None
    temperature: float | None = None
    tds: float | None = None
    turbidity: float | None = None
    transmission_index: int | None = None


class ReadingOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)
    id: int
    measured_at: datetime
    received_at: datetime
    ph: float | None
    orp: float | None
    dissolved_oxygen: float | None
    oxygen_saturation: float | None
    temperature: float | None
    tds: float | None
    turbidity: float | None
    transmission_index: int | None


class DeviceOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)
    id: str
    name: str
    frequency_count: int
    last_seen: datetime | None


class ScheduleOut(BaseModel):
    frequency_count: int
    frequency_duration: str = "Day"


class UserCreate(BaseModel):
    username: str = Field(..., min_length=3, max_length=64)
    password: str = Field(..., min_length=8)


class DeviceCreate(BaseModel):
    device_id: str = Field(..., min_length=3, max_length=32)
    key: str = Field(..., min_length=32)
    claim_code: str | None = Field(None, min_length=16)
    name: str = ""
    owner: str | None = None


class DeviceClaim(BaseModel):
    device_id: str = Field(..., min_length=3, max_length=32)
    claim_code: str = Field(..., min_length=16, max_length=128)
    name: str = Field("", max_length=100)


class DeviceRename(BaseModel):
    name: str = Field(..., min_length=1, max_length=100)


class ScheduleIn(BaseModel):
    frequency_count: int = Field(..., ge=1, le=1440)
