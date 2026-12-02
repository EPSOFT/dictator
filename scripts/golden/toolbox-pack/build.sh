set -euo pipefail
layer=toolbox-pack
payload=/tmp/golden-payload
mkdir -p "$payload"
read -r -a packages <<< "$(cat toolbox.apt)"
source debs.sh "${packages[@]}"
site=$(python3 -c 'import sysconfig; print(sysconfig.get_path("purelib"))')
uv pip install --python /usr/bin/python3 --target "$payload$site" --no-deps -r toolbox.lock
mkdir -p "$payload/usr/local/bin"
mv "$payload$site"/bin/* "$payload/usr/local/bin/"
ln -s /usr/bin/fdfind "$payload/usr/local/bin/fd"
tools=home/hermes/.hermes/tools
mkdir -p "$payload/opt/dictator/hermes-tools"
cp -a /"$tools"/{ffmpeg,node,npm,pnpm,ripgrep}-*-linux-arm64 "$payload/opt/dictator/hermes-tools/"
chown -R root:root "$payload/opt/dictator/hermes-tools"
tar -C "$payload" -I 'xz -T2 -2' -cf /mnt/golden/payload.tar.xz .
