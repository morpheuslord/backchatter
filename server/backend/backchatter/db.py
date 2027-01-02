"""Postgres and Redis connections, and migrations."""

from contextlib import asynccontextmanager
from importlib import resources

import redis.asyncio as redis_async
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb
from psycopg_pool import AsyncConnectionPool

from . import config

pool = AsyncConnectionPool(
    config.DATABASE_URL, open=False, min_size=1, max_size=12, kwargs={"row_factory": dict_row, "connect_timeout": 5},
    # After Postgres was away: look again within seconds instead of minutes, and never hand out a connection that died meanwhile.
    reconnect_timeout=5, check=AsyncConnectionPool.check_connection,
)
redis = redis_async.from_url(config.REDIS_URL)


@asynccontextmanager
async def lifespan(_app=None):
    await pool.open(wait=True, timeout=60)
    await migrate()
    try:
        yield
    finally:
        await pool.close()
        await redis.aclose()


async def migrate() -> None:
    """Apply the numbered SQL files that have not run yet. Services may start at the same time."""
    async with pool.connection() as c:
        await c.execute("SELECT pg_advisory_xact_lock(7265)")
        await c.execute("CREATE TABLE IF NOT EXISTS migrations (name text PRIMARY KEY, at timestamptz DEFAULT now())")
        done = {r["name"] for r in await (await c.execute("SELECT name FROM migrations")).fetchall()}
        files = (f for f in resources.files("backchatter.migrations").iterdir() if f.name.endswith(".sql"))
        for f in sorted(files, key=lambda f: f.name):
            if f.name not in done:
                await c.execute(f.read_text())
                await c.execute("INSERT INTO migrations (name) VALUES (%s)", (f.name,))


async def rows(sql: str, *args, **named) -> list[dict]:
    async with pool.connection() as c:
        return await (await c.execute(sql, args or named or None)).fetchall()


async def row(sql: str, *args) -> dict | None:
    async with pool.connection() as c:
        return await (await c.execute(sql, args or None)).fetchone()


async def run(sql: str, *args) -> int:
    async with pool.connection() as c:
        return (await c.execute(sql, args or None)).rowcount


def number(k: str, to: str = "float8") -> str:
    """SQL for a number in a record. New ones are checked on arrival. Whatever else an older version let in counts as missing.
    The length comes first, because a number with hundreds of digits fits no type. Trying the pattern on each would take five times as long."""
    v = f"body->>'{k}'"
    return f"CASE WHEN length({v})>18 THEN NULL WHEN jsonb_typeof(body->'{k}')='number' OR {v} ~ '^-?[0-9]+$' THEN ({v})::numeric::{to} END"


def whole(k: str) -> str:
    return number(k, "bigint")


async def setting(key: str, default=None):
    r = await row("SELECT value FROM settings WHERE key=%s", key)
    return r["value"] if r else default


async def set_setting(key: str, value) -> None:
    await run(
        "INSERT INTO settings VALUES (%s,%s) ON CONFLICT (key) DO UPDATE SET value=excluded.value", key, Jsonb(value)
    )


async def audit(who: str, what: str, **detail) -> None:
    await run("INSERT INTO audit (who,what,detail) VALUES (%s,%s,%s)", who, what, Jsonb(detail))
