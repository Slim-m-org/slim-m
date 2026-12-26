# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""One of several systems on a page: the links to choose with, the boxes that differ, and the rules that show one of them.

`home/choice.js` names the chosen one on the root as `data-show`. Without it every box is there under its own name.
Get the app and the host guide both use this.
"""
import tomllib
from pathlib import Path

import site_shell as shell

HOST = Path(__file__).resolve().parents[2] / "deploy/start/host-systems.toml"


def host_systems(path: Path = HOST) -> list[dict[str, str]]:
    return tomllib.loads(path.read_text(encoding="utf-8"))["system"]


def links(title: str, names, *, others: bool = False) -> str:
    """`names` has the name, the title and the mark of each. With `others`, the chosen one is left out."""
    rows = "\n".join(f'<a href="#{name}">{mark}{shown}</a>' for name, shown, mark in names)
    return f"""<nav class="choice{' others' if others else ''}" aria-labelledby="choice-title">
<h3 id="choice-title">{title}</h3>
{rows}
</nav>"""


def script(names, *, kept: str = "") -> str:
    """It runs before the first paint. With `kept`, the choice is remembered under that name and the first is the usual one."""
    remember = f' data-kept="{kept}"' if kept else ""
    return f'<script src="/home/choice.js" data-names="{" ".join(names)}"{remember}></script>'


def rules(names) -> str:
    return "".join(f'[data-show="{name}"] [data-for]:not([data-for="{name}"]),[data-show="{name}"] .others [href="#{name}"]{{display:none}}\n'
                   for name in names)


def box(system: dict[str, str], place: str, first: bool) -> str:
    address = f' id="{system["name"]}"' if first else ""
    return f'<div data-for="{system["name"]}"{address}>\n<h4 class="for">{system["title"]}</h4>\n{system[place].strip()}\n</div>'


def fill_host(page: str, systems: list[dict[str, str]]) -> str:
    """With a single system there is nothing to choose, and the page is that system's guide."""
    places = [key for key in systems[0] if key not in ("name", "title")]
    several = len(systems) > 1
    names = [(one["name"], one["title"], "") for one in systems]
    page = shell.fill(page, "system:script", f'\n{script([one[0] for one in names], kept="server")}\n' if several else "")
    page = shell.fill(page, "system:choice", f'\n{links("Your system", names)}\n' if several else "")
    for place in places:
        boxes = [box(one, place, place == places[0]) if several else one[place].strip() for one in systems if one[place].strip()]
        page = shell.fill(page, f"system:{place}", "\n" + "\n".join(boxes) + "\n")
    return page
