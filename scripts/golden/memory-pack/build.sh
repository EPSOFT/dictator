set -euo pipefail
layer=memory-pack
payload=/tmp/golden-payload
mkdir -p "$payload"
source debs.sh postgresql postgresql-contrib postgresql-17-pgvector python3-venv socat openssl curl
uv venv --python /usr/bin/python3 /opt/harness-hindsight
uv pip install --python /opt/harness-hindsight/bin/python --no-deps -r memory.lock
uv pip check --python /opt/harness-hindsight/bin/python
mkdir -p "$payload/opt"
mv /opt/harness-hindsight "$payload/opt/"
store="$payload/var/lib/harness-hindsight"
mkdir -p "$store/models" "$store/flashrank" "$payload/etc/harness-hindsight" "$payload/etc/systemd/system"
cp -R models/multilingual-e5-small "$store/models/"
python3 -m zipfile -e models/ms-marco-MultiBERT-L-12/ms-marco-MultiBERT-L-12.zip "$store/flashrank"
rm -rf "$store/flashrank/__MACOSX"
cp memory.env "$payload/etc/harness-hindsight/defaults"
cp harness-hindsight*.service "$payload/etc/systemd/system/"
tar -C "$payload" -I 'xz -T2 -2' -cf /mnt/golden/payload.tar.xz .
