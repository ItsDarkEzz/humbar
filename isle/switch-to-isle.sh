#!/bin/sh
cd "$(dirname "$0")"
osascript -e 'quit app "Humbar"' 2>/dev/null
pkill -x Isle 2>/dev/null
open build/Isle.app
