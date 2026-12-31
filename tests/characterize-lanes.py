"""Report behavior across versions without pinning known discrepancies as requirements."""
import contextlib
import io
from pathlib import Path
import runpy
import sys
import tempfile

board = Path(__file__).resolve().parents[1] / "tmux/agent-board.py"
collect = runpy.run_path(str(board))["collect_sessions"]
with tempfile.TemporaryDirectory() as tmp:
    session = Path(tmp) / ".pi/agent/sessions/demo/test.jsonl"
    session.parent.mkdir(parents=True)
    session.write_text('{"type":"session","cwd":"/fixture"}\n')
    for command in ("pi", "/fixture/bin/pi"):
        collect.__globals__.update(HOME=Path(tmp), alive=lambda pid: True,
            run=lambda cmd: "17 "+command if cmd[0] == "ps" else "n/fixture")
        print(command, "sessions", len(collect()))

    bridge = Path(sys.argv[1]).resolve()
    sys.path.insert(0, str(bridge.parent))
    api = runpy.run_path(str(bridge))
    child = Path(tmp) / "01-sample.md"
    child.write_text("---\nlinear: TEAM-1\nstatus: approved\n---\n\n# Sample\n\n**Repository** demo\n")
    with contextlib.redirect_stdout(io.StringIO()):
        api["save_issue"](dict(state=dict(name="Todo"), identifier="TEAM-1",
                               title="Sample", description="**Repository** demo"), child)
    print("approved after unchanged Todo refresh", api["frontmatter_value"](api["read_brief"](child)[0], "status"))
