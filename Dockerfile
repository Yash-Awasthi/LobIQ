# podman build -t lobiq . (or docker); demos, reports in ./out:
#   podman run --rm --read-only --cap-drop=ALL --security-opt=no-new-privileges \
#     --tmpfs /tmp -v "$PWD/out:/lobiq/out" lobiq
# Web UI: podman run --rm -p 8000:8000 --read-only --cap-drop=ALL lobiq lobiq studio --bind 0.0.0.0,
# then open http://localhost:8000/
# Toolchain for writing strategies (also .devcontainer): podman build --target build -t lobiq-dev .

FROM ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b AS build
ARG VCPKG_COMMIT=001713e802f5cf619a64461b918161be6a0634f0
RUN apt-get update && apt-get install -y --no-install-recommends \
      g++ cmake ninja-build git curl zip unzip tar pkg-config ca-certificates libssl-dev linux-libc-dev \
    && rm -rf /var/lib/apt/lists/*
ENV VCPKG_ROOT=/opt/vcpkg
RUN git clone https://github.com/microsoft/vcpkg "$VCPKG_ROOT" \
    && git -C "$VCPKG_ROOT" checkout -q "$VCPKG_COMMIT" \
    && "$VCPKG_ROOT/bootstrap-vcpkg.sh" -disableMetrics
WORKDIR /src
# Dependencies first, so editing the sources does not rebuild them.
COPY vcpkg.json CMakePresets.json ./
RUN "$VCPKG_ROOT/vcpkg" install --x-install-root=/opt/vcpkg_installed --triplet x64-linux
COPY . .
# Repo.Facts is excluded here on purpose: it counts `git ls-files`, and .dockerignore leaves the history
# out of the build (15 MB of it, for a test that CI runs with the history intact). Everything else in
# the suite runs, so the image cannot ship from a tree whose tests fail.
RUN cmake --preset release -DVCPKG_INSTALLED_DIR=/opt/vcpkg_installed \
    && cmake --build build/release \
    && ctest --test-dir build/release --output-on-failure -E '^Repo\.Facts$' -j"$(nproc)"

FROM ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b
RUN apt-get update && apt-get install -y --no-install-recommends libssl3t64 ca-certificates python3 \
    && rm -rf /var/lib/apt/lists/*\
    # Nothing in this image needs root: the tools read sample data, write out/ and talk to a socket.
    # A uid above 10000 cannot collide with a distribution account, and the two directories the image
    # writes to are the only ones it owns.
    && useradd --create-home --uid 10001 --shell /usr/sbin/nologin lobiq
WORKDIR /lobiq
COPY --from=build /src/build/release/apps/ build/release/apps/
COPY --from=build /src/scripts/ scripts/
COPY --from=build /src/config/ config/
COPY --from=build /src/studio/ studio/
COPY --from=build /src/data/sample/ data/sample/
COPY --from=build /src/docs/STRATEGIES.md /src/README.md ./
RUN find build/release/apps -mindepth 1 -maxdepth 1 ! -type f -exec rm -rf {} + \
    && mkdir -p /lobiq/out /lobiq/data \
    && chown lobiq:lobiq /lobiq/out /lobiq/data
ENV PATH=/lobiq/scripts:/lobiq/build/release/apps:$PATH LOBIQ_BIN=/lobiq/build/release/apps \
    LOBIQ_DATA=/lobiq/data
# Run as the user that owns out/ and data/, not as root: with --read-only and --cap-drop=ALL there is
# nothing left for this process to change outside its two directories.
USER lobiq
EXPOSE 8000
CMD ["scripts/demo/all.sh", "/lobiq/out"]
