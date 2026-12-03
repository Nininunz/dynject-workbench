# Spotlight Drawer

Experimental macOS 27.2.1 (26B131) tweak for Spotlight's Apps drawer. The
default setting widens the drawer and lays out the main app list in ten columns
instead of seven. It changes Spotlight's own `gridBrowse` sizing policy in
`SpotlightUIShared` and the column count passed to
`SPUISAppBrowseSectionBuilder` before Spotlight groups apps into rows. Ordinary
Spotlight search retains its original sizing policy.

The recommended row can show fewer than ten icons when Spotlight supplies fewer
recommendations. In the disposable VM, the main app list displayed ten columns
while the recommended row showed seven apps.

The sizing hook uses a private Swift ABI. Both hooks are limited to build
`26B131`; the sizing hook also checks the original 844-point values. A macOS
update requires rechecking the private layouts and selectors. The setting takes
effect when Spotlight relaunches.

Build with `./build.sh`. Preview installation with
`dw tweak install . --for com.apple.Spotlight --dry-run`.
