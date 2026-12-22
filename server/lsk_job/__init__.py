# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
"""lsk_job: the code behind server/lsk-job, one module per part (see each module's first line).
lsk-job imports dispatch, the one entry and allowlist; no module is reachable on its own."""
MODULES = ['settings', 'jobio', 'watch', 'changes', 'locks', 'reach', 'jdk', 'box', 'gradle', 'sdk', 'host', 'emu', 'avds', 'devices', 'setups', 'overview', 'store', 'jobs', 'tickets', 'update', 'dispatch']
