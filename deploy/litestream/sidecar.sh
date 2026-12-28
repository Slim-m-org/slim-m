#!/bin/sh
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# The litestream sidecar's two jobs, run by docker-compose.yml: `start` refuses an unconfigured bucket or an age setup that would mix plain and encrypted data, `health [max-lag-seconds]` fails when the replica falls behind the database.
set -eu

config=/sidecar/litestream.yml
# Another path only for the test.
db=${SIDECAR_DB:-/data/slimm.db}
probe=/data/.litestream-probe.db

die() {
    echo "$1" >&2
    exit 1
}

# Only age1 recipients are read: litestream takes them as a flow list, which an ssh recipient's spaces would break.
read_lines() {
    what=$1 file=$2 prefix=$3 noun=$4
    [ -r "$file" ] || die "$what is not readable: $file"
    out="$(grep -E "^$prefix" "$file" | paste -sd, -)"
    [ -n "$out" ] || die "$file holds no $noun"
    printf '%s' "$out"
}

# Age on means a -age path, both files, and the age config; age off refuses a -age path.
setup_age() {
    case "${LITESTREAM_S3_PATH:-}" in
    *-age) encrypted_path=1 ;;
    *) encrypted_path= ;;
    esac
    if [ -z "${LITESTREAM_AGE_RECIPIENTS_FILE:-}" ] && [ -z "${LITESTREAM_AGE_IDENTITY_FILE:-}" ]; then
        [ -z "$encrypted_path" ] || die "LITESTREAM_S3_PATH ends in -age, the path of an encrypted replica, but no age files are set; refusing to write plain data into it"
        return 0
    fi
    [ -n "${LITESTREAM_AGE_RECIPIENTS_FILE:-}" ] || die "LITESTREAM_AGE_RECIPIENTS_FILE is empty; age needs both a recipient and an identity file"
    [ -n "${LITESTREAM_AGE_IDENTITY_FILE:-}" ] || die "LITESTREAM_AGE_IDENTITY_FILE is empty; age needs both a recipient and an identity file"
    [ -n "$encrypted_path" ] || die "age is on, so LITESTREAM_S3_PATH must end in -age: an existing plain replica cannot be encrypted in place, and a new path starts a new generation"
    LITESTREAM_AGE_RECIPIENTS="$(read_lines recipients "$LITESTREAM_AGE_RECIPIENTS_FILE" age1 "age1 recipient")"
    LITESTREAM_AGE_IDENTITY="$(read_lines identity "$LITESTREAM_AGE_IDENTITY_FILE" AGE-SECRET-KEY- "AGE-SECRET-KEY- line")"
    export LITESTREAM_AGE_RECIPIENTS LITESTREAM_AGE_IDENTITY
    config=/sidecar/litestream-age.yml
    age_on=1
}

# A replica whose newest generation this identity cannot open is plain (or another key's), and replicating into it would mix the two.
refuse_undecryptable_replica() {
    table="$(litestream generations -config "$config" "$db" 2>&1)" || true
    printf '%s\n' "$table" | grep -Eq '^s3 .* [0-9]{4}-[0-9]{2}-' || return 0
    rm -f "$probe" "$probe-wal" "$probe-shm"
    if ! litestream restore -config "$config" -o "$probe" "$db" >/dev/null 2>&1; then
        rm -f "$probe" "$probe-wal" "$probe-shm"
        die "the newest generation under $LITESTREAM_S3_PATH cannot be opened with the age identity, so it is plain or encrypted to another key; use a new -age path"
    fi
    rm -f "$probe" "$probe-wal" "$probe-shm"
}

age_on=
setup_age

case "${1:-}" in
start)
    : "${LITESTREAM_S3_BUCKET:?LITESTREAM_S3_BUCKET is empty; set it in .env to a bucket that already exists}"
    : "${LITESTREAM_ACCESS_KEY_ID:?LITESTREAM_ACCESS_KEY_ID is empty; set it in .env}"
    : "${LITESTREAM_SECRET_ACCESS_KEY:?LITESTREAM_SECRET_ACCESS_KEY is empty; set it in .env}"
    # Litestream reads the database with an SQLite of its own, which has no key and would only see noise.
    [ ! -s "$db" ] || [ "$(head -c 15 "$db" | tr -d '\000')" = "SQLite format 3" ] || die "$db is encrypted (SLIMM_DATABASE_SEALING), and litestream cannot replicate an encrypted database; use the nightly backup profile instead (docs/OPERATING.md, Encrypting the database)"
    [ -z "$age_on" ] || refuse_undecryptable_replica
    exec litestream replicate -config "$config"
    ;;
health)
    table="$(litestream generations -config "$config" "$db" 2>&1)"
    printf '%s\n' "$table" | awk -v max="${2:-300}" '
        # Go durations such as 1h2m3s, 1.5s or -6ms; a negative or sub-second lag counts as zero.
        function seconds(d,    total, n) {
            total = 0
            if (substr(d, 1, 1) == "-") return 0
            while (match(d, /^[0-9.]+(ms|us|ns|h|m|s)/)) {
                n = substr(d, 1, RLENGTH)
                if (n ~ /(ms|us|ns)$/) { d = substr(d, RLENGTH + 1); continue }
                if (n ~ /h$/) total += n * 3600
                else if (n ~ /m$/) total += n * 60
                else total += n
                d = substr(d, RLENGTH + 1)
            }
            return total
        }
        # A generation row ends in its last-update timestamp; the header and any log line do not.
        NF == 5 && $5 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-/ && $5 > newest { newest = $5; lag = seconds($3); found = 1 }
        END {
            if (!found) { print "no replica generation yet" > "/dev/stderr"; exit 1 }
            if (lag > max) { printf "replica is %d seconds behind the database, limit %d\n", lag, max > "/dev/stderr"; exit 1 }
        }' || {
        printf '%s\n' "$table" >&2
        exit 1
    }
    ;;
*)
    echo "usage: sidecar.sh start | sidecar.sh health [max-lag-seconds]" >&2
    exit 2
    ;;
esac
