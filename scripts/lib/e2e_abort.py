# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Raised when a browser stops answering, so the run stops instead of failing every scenario after it."""


class BrowserDead(Exception):
    pass
