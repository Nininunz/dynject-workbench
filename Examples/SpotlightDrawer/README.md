# Spotlight Drawer

Experimental macOS 27.2.1 (26B131) tweak for Spotlight's Apps drawer. The
default setting widens the drawer and lays out the main app list in ten columns
instead of seven. It changes Spotlight's own `gridBrowse` sizing policy in
`SpotlightUIShared`, the column count passed to `SPUISAppBrowseSectionBuilder`,
and the maximum predicted app count requested through `ATXAppDirectoryClient`.
Ordinary Spotlight search retains its original sizing policy.

The recommended row requests enough apps to fill the selected number of columns.
It can still show fewer icons if the prediction service returns fewer distinct
apps. In the disposable VM, the main app list displayed ten columns, and the
prediction service returned ten app identities for the recommended row.

The sizing hook uses a private Swift ABI. Both hooks are limited to build
`26B131`; the sizing hook also checks the original 844-point values. A macOS
update requires rechecking the private layouts and selectors. The setting takes
effect when Spotlight relaunches.

Build with `./build.sh`. Preview installation with
`dw tweak install . --for com.apple.Spotlight --dry-run`.
