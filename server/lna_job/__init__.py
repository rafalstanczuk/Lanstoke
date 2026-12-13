# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Rafał Stańczuk and the LocalNetworkAndroidAgents contributors
"""lna_job: the code behind server/lna-job, one module per part (see each module's first line).
lna-job imports dispatch, the one entry and allowlist; no module is reachable on its own."""
MODULES = ['settings', 'jobio', 'locks', 'jdk', 'box', 'gradle', 'sdk', 'host', 'emu', 'avds', 'devices', 'overview', 'jobs', 'update', 'dispatch']
