import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

resources = Path(sys.argv[1]).resolve()


def run(commands):
    with tempfile.TemporaryDirectory(prefix="chess-engine-") as working_directory:
        for pattern in ("*.opn", "sjeng.rc"):
            for path in resources.glob(pattern):
                shutil.copyfile(path, Path(working_directory) / path.name)
        return subprocess.run(
            [resources / "sjeng.ChessEngine"],
            cwd=working_directory,
            input="\n".join(["xboard", "new", *commands, "quit", ""]),
            text=True,
            capture_output=True,
            timeout=30,
            check=True,
        ).stdout


def check_counts(name, position, expected):
    output = run(["force", *position, *(f"perft {depth + 1}" for depth in range(len(expected)))])
    found = [int(count) for count in re.findall(r"Raw nodes for depth \d+: (\d+)", output)]
    if found != expected:
        raise AssertionError(f"{name}: {found} != {expected}\n{output}")
    print(f"{name}: {', '.join(map(str, found))}")


def check_protocol(name, commands, expected):
    output = run(commands)
    for line in expected:
        if line not in output.splitlines():
            raise AssertionError(f"{name}: missing {line!r}\n{output}")
    print(f"{name}: passed")


for book in ("nbook.db", "zbook.db"):
    if (resources / book).stat().st_size == 0:
        raise AssertionError(f"Empty bundled opening book: {book}")

check_counts("Starting position perft", [], [20, 400, 8902, 197281, 4865609])
check_counts("Castling-rich position perft", [
    "setboard r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
], [48, 2039, 97862, 4085603])
check_protocol("Move validation and takeback", [
    "force", "confirm_moves", "e2e5", "e2e4", "e7e5", "g1f3", "remove", "c7c5",
], ["Illegal move: e2e5", "Legal move: e2e4", "Legal move: g1f3", "Legal move: c7c5"])
check_protocol("Restore a black-to-move starting position", [
    "force", "black", "setboard 4k3/8/8/8/8/8/8/4K2R b - - 7 12",
    "confirm_moves", "e8e7", "h1h7",
], ["Legal move: e8e7", "Legal move: h1h7"])
check_protocol("Engine checkmate", [
    "force", "f2f3", "e7e5", "g2g4", "sd 2", "go",
], ["move d8h4", "0-1 {Black Mates}"])
check_protocol("Crazyhouse drop", [
    "variant crazyhouse", "force", "confirm_moves", "e2e4", "d7d5", "e4d5", "g8f6", "P@e4",
], ["Legal move: P@e4"])
for variant in ("suicide", "losers"):
    check_protocol(f"{variant.capitalize()} mandatory capture", [
        f"variant {variant}", "force", "confirm_moves", "e2e4", "d7d5", "g1f3", "e4d5",
    ], ["Illegal move: g1f3", "Legal move: e4d5"])
