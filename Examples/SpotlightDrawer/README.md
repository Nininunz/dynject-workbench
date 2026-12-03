# Spotlight Drawer

Sets the number of columns in Spotlight’s Apps grid on macOS 27.2.1 (build
`26B131`). Turn on **Custom columns** and choose 5–16 columns. The default is
10. The drawer widens to fit the selected count, up to the space available on
the active display.

The recommended row asks for one app per column. It can still show fewer if
macOS has fewer suggestions.

**Lock window position** (on by default) stops the Spotlight window being
dragged and clears a position saved by an earlier drag, so it always opens
where macOS puts it.

With Siri AI turned on, macOS runs the Apps drawer inside Siri AI
(`com.apple.campo`) instead of Spotlight, so install the tweak for both.

Build with `./build.sh`. Settings apply the next time the drawer opens; no
restart is needed.
