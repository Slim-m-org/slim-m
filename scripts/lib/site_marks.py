# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The marks of Discord and Slack, in their own shapes and colours.

They belong to their owners and only name the service somebody moves from. Do not recolour, crop or redraw them.
The drawings are from gilbarbara/logos (CC0). Every page that shows one also says whose they are, with `whose`.
"""

MARKS = {
    "discord": ("0 0 256 199",
             '<path fill="#5865f2" d="M216.856 16.597A208.5 208.5 0 0 0 164.042 0c-2.275 4.113-4.933 9.645-6.7'
             '66 14.046q-29.538-4.442-58.533 0c-1.832-4.4-4.55-9.933-6.846-14.046a207.8 207.8 0 0 0-52.855 16.'
             '638C5.618 67.147-3.443 116.4 1.087 164.956c22.169 16.555 43.653 26.612 64.775 33.193A161 161 0 0'
             ' 0 79.735 175.3a136.4 136.4 0 0 1-21.846-10.632a109 109 0 0 0 5.356-4.237c42.122 19.702 87.89 19'
             '.702 129.51 0a132 132 0 0 0 5.355 4.237a136 136 0 0 1-21.886 10.653c4.006 8.02 8.638 15.67 13.87'
             '3 22.848c21.142-6.58 42.646-16.637 64.815-33.213c5.316-56.288-9.08-105.09-38.056-148.36M85.474 1'
             '35.095c-12.645 0-23.015-11.805-23.015-26.18s10.149-26.2 23.015-26.2s23.236 11.804 23.015 26.2c.0'
             '2 14.375-10.148 26.18-23.015 26.18m85.051 0c-12.645 0-23.014-11.805-23.014-26.18s10.148-26.2 23.'
             '014-26.2c12.867 0 23.236 11.804 23.015 26.2c0 14.375-10.148 26.18-23.015 26.18"/>'),
    "slack": ("0 0 256 256",
             '<path fill="#e01e5a" d="M53.841 161.32c0 14.832-11.987 26.82-26.819 26.82S.203 176.152.203 161.3'
             '2c0-14.831 11.987-26.818 26.82-26.818H53.84zm13.41 0c0-14.831 11.987-26.818 26.819-26.818s26.819'
             ' 11.987 26.819 26.819v67.047c0 14.832-11.987 26.82-26.82 26.82c-14.83 0-26.818-11.988-26.818-26.'
             '82z"/><path fill="#36c5f0" d="M94.07 53.638c-14.832 0-26.82-11.987-26.82-26.819S79.239 0 94.07 0'
             's26.819 11.987 26.819 26.819v26.82zm0 13.613c14.832 0 26.819 11.987 26.819 26.819s-11.987 26.819'
             '-26.82 26.819H26.82C11.987 120.889 0 108.902 0 94.069c0-14.83 11.987-26.818 26.819-26.818z"/><pa'
             'th fill="#2eb67d" d="M201.55 94.07c0-14.832 11.987-26.82 26.818-26.82s26.82 11.988 26.82 26.82s-'
             '11.988 26.819-26.82 26.819H201.55zm-13.41 0c0 14.832-11.988 26.819-26.82 26.819c-14.831 0-26.818'
             '-11.987-26.818-26.82V26.82C134.502 11.987 146.489 0 161.32 0s26.819 11.987 26.819 26.819z"/><pat'
             'h fill="#ecb22e" d="M161.32 201.55c14.832 0 26.82 11.987 26.82 26.818s-11.988 26.82-26.82 26.82c'
             '-14.831 0-26.818-11.988-26.818-26.82V201.55zm0-13.41c-14.831 0-26.818-11.988-26.818-26.82c0-14.8'
             '31 11.987-26.818 26.819-26.818h67.25c14.832 0 26.82 11.987 26.82 26.819s-11.988 26.819-26.82 26.'
             '819z"/>'),
}


def mark(name: str) -> str:
    box, body = MARKS[name]
    return f'<svg class="mark" viewBox="{box}" aria-hidden="true">{body}</svg>'


def whose(slack: bool) -> str:
    said = "Discord is a trademark of Discord Inc. slim-m is not affiliated with it."
    if slack:
        said = "Discord is a trademark of Discord Inc. and Slack of Slack Technologies, LLC. slim-m is not affiliated with either."
    return f'\n<p class="soft marks">{said}</p>'


def services(address: str) -> str:
    """The two guides for moving, side by side, with the one that is open marked."""
    rows = "\n".join(
        f'<a href="{to}"{' aria-current="page"' if to == address else ""}>{mark(name)}{name.title()}</a>'
        for name, to in (("discord", "/move/"), ("slack", "/move/slack/")))
    return f'\n<nav class="choice services" aria-label="Where you move from">\n{rows}\n</nav>\n'
