#!/usr/bin/env python3
"""Update the command help and Hammerspoon snippet embedded in README.md."""

from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[1]
README = ROOT / "README.md"


def block(begin: str, end: str, language: str, body: str) -> str:
    return f"{begin}\n```{language}\n{body.rstrip()}\n```\n{end}"


def replace(text: str, begin: str, end: str, generated: str) -> str:
    start = text.index(begin)
    finish = text.index(end, start) + len(end)
    return text[:start] + generated + text[finish:]


help_text = subprocess.check_output(
    ["go", "run", "./cmd/kobodraw-hub", "help", "all"],
    cwd=ROOT / "server",
    text=True,
)
snippet = (ROOT / "hammerspoon/KoboDraw.spoon/snippet.lua").read_text()
readme = README.read_text()
readme = replace(
    readme,
    "<!-- hub-help:begin -->",
    "<!-- hub-help:end -->",
    block("<!-- hub-help:begin -->", "<!-- hub-help:end -->", "text", help_text),
)
readme = replace(
    readme,
    "<!-- hub-snippet:begin -->",
    "<!-- hub-snippet:end -->",
    block("<!-- hub-snippet:begin -->", "<!-- hub-snippet:end -->", "lua", snippet),
)
README.write_text(readme)
