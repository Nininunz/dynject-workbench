# Spotlight Drawer

Experimental macOS 27.2.1 (26B131) tweak for Spotlight's Apps drawer. The
default setting widens the drawer, lays out the main app list in ten columns
instead of seven, and requests an 800-point Apps grid height.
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

The height slider requests 520–1200 points in 40-point steps. The tweak caps
the grid height using the display's usable height, leaving room for Spotlight's
search field and a margin. The effective height can therefore be lower than
the selected value on smaller displays. Turn off Custom height to restore
Apple's original height policy.

The sizing hook uses a private Swift ABI. All hooks are limited to build
`26B131`; the sizing hook also checks the original 844-point values. A macOS
update requires rechecking the private layouts and selectors. The setting takes
effect when Spotlight relaunches.

Build with `./build.sh`. Preview installation with
`dw tweak install . --for com.apple.Spotlight --dry-run`.
