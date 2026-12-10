# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Raised by a scenario that does not run here, so the run records a skip.

Either it is opt-in and was not selected, or it needs something this harness does not serve.
"""


class Skip(Exception):
    pass
