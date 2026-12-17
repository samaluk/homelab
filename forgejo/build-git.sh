#!/bin/sh
# Run on an amd64 Docker build host. The only output is a new directory.
set -eu
cd "$(dirname "$0")"
image=$(docker compose config --no-interpolate --images)
version=2.54.1
sha256=ca988eb9af7d8770339df7cdc38106fec8244664ff886840767cb9be3ef0e16c
out=${1:?Supply an absolute path to a new output directory}
case "$out" in /*) ;; *) exit 1 ;; esac
mkdir "$out"
curl -fsSL "https://www.kernel.org/pub/software/scm/git/git-$version.tar.xz" -o "$out/git.tar.xz"
echo "$sha256  $out/git.tar.xz" | sha256sum -c -
docker run --rm -i --platform linux/amd64 --user 0 --entrypoint sh \
  -v "$out:/out" "$image" -s "$version" <<'BUILD'
set -eu
test "$(git --version)" = "git version $1"
apk add --no-cache build-base curl-dev pcre2-dev zlib-dev expat-dev xz
cd /tmp
tar xf /out/git.tar.xz
cd "git-$1"
set -- git git-remote-http git-http-fetch git-http-push
make -j8 prefix=/usr CSPRNG_METHOD=urandom USE_LIBPCRE2=YesPlease \
  NO_GETTEXT=YesPlease NO_TCLTK=YesPlease NO_PERL=YesPlease \
  NO_PYTHON=YesPlease NO_REGEX=YesPlease \
  CFLAGS="-O2 -fstack-protector-strong -fPIE" LDFLAGS="-pie -Wl,-z,relro,-z,now" "$@"
strip "$@"
mkdir /out/bin
cp "$@" /out/bin/
BUILD
(cd "$out/bin" && sha256sum git*) > "$out/SHA256SUMS"
