"""What the owner deletes goes everywhere: the records, their packets, and what analyses copied from them."""

from uuid import UUID

from . import db, packet_store

GONE = "Deleted together with the records it showed"


async def records(ids: list[UUID]) -> int:
    """Delete these records. Evidence always stays, and so does a finding that the owner put in a collection."""
    async with db.pool.connection() as c:
        gone = [r["id"] for r in await (await c.execute("DELETE FROM records WHERE id=ANY(%s) AND NOT evidence RETURNING id", (ids,))).fetchall()]
        runs = [r["run"] for r in await (await c.execute("WITH d AS (DELETE FROM ai_pack WHERE record=ANY(%s) RETURNING run) SELECT DISTINCT run FROM d", (gone,))).fetchall()]
        # What the model read is kept word for word, and nothing says which records are in it
        await c.execute("UPDATE ai_steps SET args='{}', result=%s WHERE run=ANY(%s)", (GONE, runs))
        # A finding of the phone's has its record's id
        await c.execute("DELETE FROM findings f WHERE id=ANY(%s) AND NOT EXISTS (SELECT 1 FROM collection_items i WHERE i.ref_kind='finding' AND i.ref=f.id::text)", (gone,))
    await packet_store.forget(gone)
    return len(gone)


async def device(ident: str) -> int:
    """Everything one phone sent, with the findings about it. A finding stays while evidence still proves it."""
    n = await records([r["id"] for r in await db.rows("SELECT id FROM records WHERE device=%s", ident)])
    await packet_store.forget_device(ident)
    await db.run("DELETE FROM findings f WHERE device=%s AND NOT EXISTS (SELECT 1 FROM collection_items i WHERE i.ref_kind='finding' AND i.ref=f.id::text) "
                 "AND NOT EXISTS (SELECT 1 FROM records r WHERE r.id=ANY(f.evidence))", ident)
    return n + await db.run("DELETE FROM ble_rows WHERE device=%s", ident)
