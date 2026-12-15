# Mobile responsiveness report

15 Dec 2026, headless Chromium (`tests/browser/sweep.cjs`). Every page in the repo (63) opened at **360 px** (phone), **768 px** (tablet) and **1280 px** (desktop) = 189 page views. Dashboards were opened signed in with realistic mocked data.

Check: the page must not be wider than the screen (no sideways scroll) and must not throw JavaScript errors.

| Result before fixes | Fix | Result after |
|---|---|---|
| `/account/` sideways scroll at all three widths (hidden rating inputs stretched to full width) | inputs pinned inside their buttons | clean |
| `/driver-code-of-conduct.html` 385 px wide at 360 px (table) | tables now scroll inside their box (`.tbl-wrap`) | clean |
| other 61 pages | — | clean |

**Final: 189/189 page views, no horizontal overflow, no JavaScript errors.**

Screens checked by eye at 360 px: customer My trips (login, trip cards, rating form), partner portal (header with wallet, tabs, offer card with Accept / Not for me), admin (tabs with counts, follow-up cards, actions). Buttons are full-size, nothing is hidden, tabs scroll sideways inside the tab bar by design.

Not covered: real devices (iOS Safari, Android Chrome keyboards), driver and fleet screens (not built).
