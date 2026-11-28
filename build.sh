#!/bin/bash

set -e

RUN_PATH="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$RUN_PATH"

# Set version
if [ -z "$1" ]; then
    export VERSION=$(git rev-parse --abbrev-ref HEAD)-SNAPSHOT
else
    export VERSION=$1
fi

# Build the native executable locally (GraalVM native-image) and package it in a Docker image.
# Note: bootBuildImage (Cloud Native Buildpacks) is not used because the lifecycle creator
# hangs on this host during its "Ensuring privileges" step.
./gradlew clean nativeCompile -PappVersion=$VERSION --stacktrace
docker build -t simple_file_vault:$VERSION -f Dockerfile .
