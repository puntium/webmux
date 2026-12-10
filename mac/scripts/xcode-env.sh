# Sourced by the mac/ scripts and the Makefile's mac targets. xcodebuild, the
# Metal compiler and XCTest exist only in the full Xcode; when the active
# developer directory is the Command Line Tools (`xcode-select -p`), point
# this process at Xcode instead. A DEVELOPER_DIR already set is left alone.
# The system-wide fix is `sudo xcode-select -s /Applications/Xcode.app`.
if [ -z "${DEVELOPER_DIR:-}" ]; then
  case "$(xcode-select -p 2>/dev/null)" in
    */Xcode*.app/Contents/Developer) ;;
    *)
      if [ -d /Applications/Xcode.app/Contents/Developer ]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
      else
        echo "Xcode is not the active developer directory and /Applications/Xcode.app is missing: install Xcode, or set DEVELOPER_DIR" >&2
      fi
      ;;
  esac
fi
