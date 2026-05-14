#!/usr/bin/env bash
# Downloads gradle-wrapper.jar so ./gradlew works without a pre-installed Gradle.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WRAPPER_VERSION="8.10"
JAR_URL="https://raw.githubusercontent.com/gradle/gradle/v${WRAPPER_VERSION}.0/gradle/wrapper/gradle-wrapper.jar"
mkdir -p "$DIR/gradle/wrapper"
curl -fsSL "$JAR_URL" -o "$DIR/gradle/wrapper/gradle-wrapper.jar"
chmod +x "$DIR/gradlew" "$DIR/gradlew.bat" 2>/dev/null || true
echo "Wrapper installed. Run: ./gradlew --version"
