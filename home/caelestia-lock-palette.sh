# caelestia-lock-palette: gives the lock screen its own components, coloured by assets/lock-scheme.json.
cp -r --no-preserve=mode components modules/lock/components
sed -e 's/readonly property M3Palette palette: .*/readonly property M3Palette palette: current/' \
  -e 's/readonly property bool light: .*/readonly property bool light: currentLight/' \
  -e 's/Component.onCompleted: .*/Component.onCompleted: root.load(schemeFile.text(), false)/' \
  -e 's/Hypr.extras.batchMessage.*/return;/' \
  -e 's|path: `${Paths.state}/scheme.json`|id: schemeFile\n\n        path: Quickshell.shellPath("assets/lock-scheme.json")\n        blockLoading: true|' \
  -e '/watchChanges: true/d' -e '/onFileChanged: reload()/d' -e '/onLoaded: root.load/d' \
  services/Colours.qml > services/LockColours.qml
grep -q 'schemeFile$' services/LockColours.qml
find modules/lock -name '*.qml' -exec \
  sed -i -e 's/\bqs\.components\b/qs.modules.lock.components/' -e 's/\bColours\b/LockColours/g' {} +
