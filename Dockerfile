# Two variants, both from this file: `dev` (the default, last stage) has the compiler, vcpkg, the
# warm ccache and the tested release tree under /src; `slim` is the runtime stage (also published as
# `release`, the name CI builds) with the built tools, the studio and the sample data, and writes
# ./out. Tags carry the commit: lobiq-dev:<sha12> and lobiq-slim:<sha12>.
#   podman build -t lobiq-dev .
#   podman build --target slim -t lobiq-slim .
#   podman run --rm --read-only --cap-drop=ALL --security-opt=no-new-privileges \
#     --tmpfs /tmp -v "$PWD/out:/lobiq/out" lobiq
# Web UI: podman run --rm -p 8000:8000 --read-only --cap-drop=ALL lobiq lobiq studio --bind 0.0.0.0,
# then open http://localhost:8000/

FROM ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b AS build
ARG VCPKG_COMMIT=001713e802f5cf619a64461b918161be6a0634f0
# ccache is here for the build-speed item: it compiles every translation unit once in this stage, so
# the image carries a populated cache and a rebuild in a container from it hits it.
RUN apt-get update && apt-get install -y --no-install-recommends \
      g++ cmake ninja-build git curl zip unzip tar pkg-config ca-certificates libssl-dev linux-libc-dev \
      ccache \
    && rm -rf /var/lib/apt/lists/*
ENV VCPKG_ROOT=/opt/vcpkg CCACHE_DIR=/opt/ccache CCACHE_MAXSIZE=2G
RUN git clone https://github.com/microsoft/vcpkg "$VCPKG_ROOT" \
    && git -C "$VCPKG_ROOT" checkout -q "$VCPKG_COMMIT" \
    && "$VCPKG_ROOT/bootstrap-vcpkg.sh" -disableMetrics
WORKDIR /src
# Dependencies first, so editing the sources does not rebuild them.
COPY vcpkg.json CMakePresets.json ./
RUN "$VCPKG_ROOT/vcpkg" install --x-install-root=/opt/vcpkg_installed --triplet x64-linux
COPY . .
ARG JOBS=4
# .dockerignore leaves the history out of the build, so git cannot name the commit inside the image;
# scripts/lobiq reads this instead and reports "unknown" when neither is there.
ARG LOBIQ_COMMIT=unknown
ENV LOBIQ_COMMIT=$LOBIQ_COMMIT
# Repo.Facts is excluded here on purpose: it counts `git ls-files`, and .dockerignore leaves the history
# out of the build (15 MB of it, for a test that CI runs with the history intact). Everything else in
# the suite runs, so the image cannot ship from a tree whose tests fail.
RUN cmake --preset release -DVCPKG_INSTALLED_DIR=/opt/vcpkg_installed \
      -DCMAKE_CXX_COMPILER_LAUNCHER=ccache \
    && cmake --build build/release -j"${JOBS}" \
    && ctest --test-dir build/release --output-on-failure -E '^Repo\.Facts$' -j"${JOBS}"

FROM ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b AS release
RUN apt-get update && apt-get install -y --no-install-recommends libssl3t64 ca-certificates python3 \
    && rm -rf /var/lib/apt/lists/*\
    # Nothing in this image needs root: the tools read sample data, write out/ and talk to a socket.
    # A uid above 10000 cannot collide with a distribution account, and the two directories the image
    # writes to are the only ones it owns.
    && useradd --create-home --uid 10001 --shell /usr/sbin/nologin lobiq
WORKDIR /lobiq
# scripts/lobiq reports this when there is no git history; the build stage takes the same argument.
ARG LOBIQ_COMMIT=unknown
ENV LOBIQ_COMMIT=$LOBIQ_COMMIT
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

# The `-slim` tag target: the runtime stage under the variant name the plans and scripts use. CI and
# the release jobs keep building `--target release`, which is the same stage.
FROM release AS slim

# The last stage, so a plain `build` makes the image a developer can use: no second copy of vcpkg or
# of the dependencies, and the build tree is the one the tests above passed on.
FROM build AS dev
ENV PATH=/src/scripts:$PATH
WORKDIR /src
CMD ["bash"]
