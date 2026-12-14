#!/bin/sh
set -eu

cd "$CI_PRIMARY_REPOSITORY_PATH/PulsHealth"

cat > Config/Local.xcconfig <<EOF
DEVELOPMENT_TEAM = 4X4GNE86K2
CODE_SIGN_STYLE = Automatic
EOF

brew install xcodegen
xcodegen generate
