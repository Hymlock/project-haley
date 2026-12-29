"""Synthetic D2 history capacity oracle; no transport, storage or owner data."""
from dataclasses import dataclass
from hashlib import sha256
from struct import Struct
from time import perf_counter

TURN_COUNT = 20_000
BODY_BYTES = 2_048
PAGE_BYTES = 65_536
RECORD = Struct(">II")
ROWS_PER_PAGE = PAGE_BYTES // (RECORD.size + BODY_BYTES)

def fixed_body(number):
    marker = f"synthetic-turn-{number:06d}".encode("ascii")
    return marker.ljust(BODY_BYTES, b"x")

def page(start):
    return b"".join(
        RECORD.pack(number, BODY_BYTES) + fixed_body(number)
        for number in range(start, min(start + ROWS_PER_PAGE, TURN_COUNT))
    )

@dataclass
class Oracle:
    """Checks only size, sequencing and atomic publication in the fixture."""
    next_turn: int = 0
    complete: bool = False

    def consume(self, payload):
        if self.complete or not payload or len(payload) > PAGE_BYTES:
            return False
        next_turn, offset = self.next_turn, 0
        while offset < len(payload):
            if len(payload) - offset < RECORD.size:
                return False
            number, size = RECORD.unpack_from(payload, offset)
            offset += RECORD.size
            if number != next_turn or number >= TURN_COUNT or size != BODY_BYTES:
                return False
            if offset + size > len(payload):
                return False
            if payload[offset:offset + size] != fixed_body(number):
                return False
            offset += size
            next_turn += 1
        self.next_turn = next_turn
        return True

    def publication(self):
        self.complete = self.next_turn == TURN_COUNT
        return TURN_COUNT if self.complete else 0

def main():
    rc = Oracle()
    rows, total, max_page = 0, 0, 0
    digest = sha256()
    started = perf_counter()
    for start in range(0, TURN_COUNT, ROWS_PER_PAGE):
        chunk = page(start)
        assert len(chunk) <= PAGE_BYTES
        if rows == 20:
            # No publication at an interrupted boundary. Future, partial and
            # replayed pages cannot advance the cursor during reconnect.
            assert rc.publication() == 0
            saved = rc.next_turn
            assert not rc.consume(page(start + ROWS_PER_PAGE))
            assert not rc.consume(chunk[:-1])
            assert not rc.consume(page(start - ROWS_PER_PAGE))
            assert not rc.consume(chunk + b"x" * PAGE_BYTES)
            corrupted = bytearray(chunk)
            corrupted[-1] ^= 1
            assert not rc.consume(corrupted)
            assert rc.next_turn == saved
        assert rc.consume(chunk)
        if start + ROWS_PER_PAGE < TURN_COUNT:
            assert rc.publication() == 0
        digest.update(chunk)
        rows += 1
        total += len(chunk)
        max_page = max(max_page, len(chunk))
    assert rc.publication() == TURN_COUNT
    assert total == TURN_COUNT * (RECORD.size + BODY_BYTES)
    assert not rc.consume(page(0))
    print(f"turns={TURN_COUNT} pages={rows} transfer_fixture_bytes={total} "
          f"max_page_bytes={max_page} sha256={digest.hexdigest()} "
          f"isolated_fixture_ms={round(1000 * (perf_counter() - started))}")

if __name__ == "__main__":
    main()
