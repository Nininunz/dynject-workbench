# Spotlight Drawer

Experimental macOS 27.2.1 (26B131) tweak for Spotlight's Apps drawer. The
default setting widens the drawer, lays out the main app list in ten columns
instead of seven, and raises the Apps grid minimum height from 520 to 800 points.
It changes Spotlight's own `gridBrowse` sizing policy in
`SpotlightUIShared`, the column count passed to `SPUISAppBrowseSectionBuilder`,
and the maximum predicted app count requested through `ATXAppDirectoryClient`.
Ordinary Spotlight search retains its original sizing policy.

The recommended row requests enough apps to fill the selected number of columns.
It can still show fewer icons if the prediction service returns fewer distinct
apps. In the disposable VM, the main app list displayed ten columns, and the
prediction service returned ten app identities for the recommended row.

The column slider requests 5–16 columns. Spotlight fits the request to the
display containing its window (or the pointer before the window exists),
leaving at least 48 points at each side. The grid, app sections, and
recommendation request use the same effective column count. Moving Spotlight
to a different display may change that count the next time the drawer opens.

The height slider requests a 520–1200-point minimum in 40-point steps. The
tweak caps that minimum using the display's usable height, leaving room for
Spotlight's search field and a margin. The effective minimum can therefore be
lower than the selected value on smaller displays. Turn off Custom height to
restore Apple's original height policy. Spotlight may still use a taller window
when its content needs more room.

Spotlight can remember a dragged window position and reuse it after the Apps
drawer changes size. The tweak centers the Apps window on its display while
the grid opens and settles, using the display's usable area. Ordinary Spotlight
search is not repositioned.

The sizing hook uses a private Swift ABI. All hooks are limited to build
`26B131`; the sizing hook also checks the original 844-point values. A macOS
update requires rechecking the private layouts and selectors. The setting takes
effect when Spotlight relaunches.

Build with `./build.sh`. Preview installation with
`dw tweak install . --for com.apple.Spotlight --dry-run`.
