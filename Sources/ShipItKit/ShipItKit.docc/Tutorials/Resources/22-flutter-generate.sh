#!/bin/sh
# One Shipfile per platform. generate writes Shipfile.yml, so move the first one.
shipit generate --goal beta --platform android
mv Shipfile.yml Shipfile.android.yml
shipit generate --goal beta --platform ios
