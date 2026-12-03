import os
from sqlalchemy import create_engine, inspect, text
from sqlalchemy.orm import sessionmaker, DeclarativeBase


def normalize_url(url: str) -> str:
    """Accept the URL exactly as Neon/Render show it.

    They hand out postgres:// or postgresql:// URLs; SQLAlchemy needs the driver named
    (psycopg 3). Query options such as ?sslmode=require pass through to libpq unchanged.
    """
    for prefix in ("postgres://", "postgresql://"):
        if url.startswith(prefix):
            return "postgresql+psycopg://" + url[len(prefix):]
    return url


DATABASE_URL = normalize_url(os.environ.get("WQ_DATABASE_URL", "sqlite:///./waterquality.db"))

if DATABASE_URL.startswith("sqlite"):
    engine = create_engine(DATABASE_URL, connect_args={"check_same_thread": False})
else:
    # Neon suspends idle databases and closes their connections: test each pooled
    # connection before use and recycle them well inside the idle timeout.
    # prepare_threshold=None: no server-side prepared statements, which is safe behind
    # Neon's PgBouncer pooler ("-pooler" hosts) in transaction mode.
    engine = create_engine(DATABASE_URL, pool_pre_ping=True, pool_recycle=240, pool_size=5, max_overflow=5,
                           connect_args={"prepare_threshold": None})

SessionLocal = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)


class Base(DeclarativeBase):
    pass


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


# Columns added after the first release: create_all() only creates missing tables, so
# existing databases get these with ALTER TABLE (idempotent, runs at every start-up).
ADDED_COLUMNS = {"devices": {"claim_code_hash": "VARCHAR(64)"}}


def init_db():
    from . import models  # noqa: F401  (registers tables)
    Base.metadata.create_all(bind=engine)
    insp = inspect(engine)
    with engine.begin() as conn:
        for table, cols in ADDED_COLUMNS.items():
            have = {c["name"] for c in insp.get_columns(table)}
            for name, ddl in cols.items():
                if name not in have:
                    conn.execute(text(f"ALTER TABLE {table} ADD COLUMN {name} {ddl}"))
