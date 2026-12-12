#!/usr/bin/env bash
set -e

echo "▶ Valhalla UK bootstrap starting..."

# ------------------------------
# 0️⃣ Base packages
# ------------------------------
# jq is used by update-valhalla.sh, flock (util-linux) by the cron jobs.
echo "▶ Installing base packages..."
sudo apt update
sudo apt install -y ca-certificates curl gnupg lsb-release jq wget util-linux

# ------------------------------
# 1️⃣ Install Docker if missing
# ------------------------------
if ! command -v docker &> /dev/null; then
  echo "▶ Installing Docker..."
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /usr/share/keyrings/docker.gpg
  echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker.gpg] \
    https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
  sudo apt update
  sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  sudo usermod -aG docker "$USER"
fi

# ------------------------------
# 2️⃣ Docker Compose v2 plugin
# ------------------------------
# The scripts call `docker compose` (v2 plugin), not the old standalone `docker-compose`.
if ! docker compose version &> /dev/null; then
  echo "▶ Installing Docker Compose plugin..."
  sudo apt update
  sudo apt install -y docker-compose-plugin || sudo apt install -y docker-compose-v2
fi

# A docker group added by usermod above only applies to new logins, so this shell may not have it yet.
# Run Docker steps in this script through as_docker so a fresh server doesn't fail with "permission denied".
as_docker() {
  if docker info &> /dev/null; then
    "$@"
  else
    sg docker -c "$(printf '%q ' "$@")"
  fi
}

# ------------------------------
# 3️⃣ Install Java + Planetiler
# ------------------------------
if ! command -v java &> /dev/null || ! java -version 2>&1 | head -n1 | grep -Eq '"(21|22|23|24|25|26)'; then
  echo "▶ Installing OpenJDK 21..."
  sudo apt update
  sudo apt install -y openjdk-21-jre-headless
fi

BASE="$HOME/valhalla"
mkdir -p "$BASE"/{tiles,osm,scripts,planetiler,pmtiles}

PLANETILER_JAR="$BASE/planetiler/planetiler.jar"

if [ ! -f "$PLANETILER_JAR" ]; then
  echo "▶ Downloading Planetiler..."
  curl -fL \
    https://github.com/onthegomap/planetiler/releases/latest/download/planetiler.jar \
    -o "$PLANETILER_JAR"
fi

echo "▶ Java:"
java -version

echo "▶ Planetiler:"
ls -lh "$PLANETILER_JAR"

# ------------------------------
# 4️⃣ Install rclone
# ------------------------------
if ! command -v rclone &> /dev/null; then
  echo "▶ Installing rclone..."
  sudo apt install -y rclone
fi

# ------------------------------
# 5️⃣ docker-compose.yml
# ------------------------------
# Valhalla listens on localhost only; the dispatch server reaches it locally.
# (Publishing "8002:8002" would expose the routing API to the internet.)
cat > "$BASE/docker-compose.yml" <<'EOF'
services:
  valhalla:
    image: ghcr.io/valhalla/valhalla:latest
    container_name: valhalla
    ports:
      - "127.0.0.1:8002:8002"
    volumes:
      - ./:/data/valhalla
      - ./valhalla.json:/valhalla.json
    command: valhalla_service /valhalla.json
    restart: unless-stopped
EOF

# ------------------------------
# 6️⃣ valhalla.json
# ------------------------------
# mjolnir.traffic_extract points at the traffic.tar symlink that update-valhalla.sh keeps current. Valhalla
# memory-maps that file and reads live speeds and closures from it on every route that sends a date_time.
cat > "$BASE/valhalla.json" <<'EOF'
{
  "additional_data": {
    "elevation": "/data/valhalla/elevation_data"
  },
  "httpd": {
    "service": {
      "drain_seconds": 28,
      "interrupt": "ipc:///tmp/interrupt",
      "listen": "tcp://*:8002",
      "loopback": "ipc:///tmp/loopback",
      "shutdown_seconds": 1,
      "timeout_seconds": -1
    }
  },
  "loki": {
    "actions": [
      "locate",
      "route",
      "height",
      "sources_to_targets",
      "optimized_route",
      "isochrone",
      "trace_route",
      "trace_attributes",
      "transit_available",
      "expansion",
      "centroid",
      "status"
    ],
    "logging": {
      "color": true,
      "file_name": "path_to_some_file.log",
      "long_request": 100.0,
      "type": "std_out"
    },
    "service": {
      "proxy": "ipc:///tmp/loki"
    },
    "service_defaults": {
      "heading_tolerance": 60,
      "minimum_reachability": 50,
      "node_snap_tolerance": 5,
      "radius": 0,
      "search_cutoff": 35000,
      "street_side_max_distance": 1000,
      "street_side_tolerance": 5,
      "mvt_cache_min_zoom": 12,
      "mvt_min_zoom_road_class": [7, 7, 8, 11, 11, 12, 13, 14]
    },
    "use_connectivity": true
  },
  "meili": {
    "auto": {
      "search_radius": 50,
      "turn_penalty_factor": 200
    },
    "bicycle": {
      "turn_penalty_factor": 140
    },
    "customizable": [
      "mode",
      "search_radius",
      "turn_penalty_factor",
      "gps_accuracy",
      "interpolation_distance",
      "sigma_z",
      "beta",
      "max_route_distance_factor",
      "max_route_time_factor"
    ],
    "default": {
      "beta": 3,
      "breakage_distance": 2000,
      "geometry": false,
      "gps_accuracy": 5.0,
      "interpolation_distance": 10,
      "max_route_distance_factor": 5,
      "max_route_time_factor": 5,
      "max_search_radius": 100,
      "route": true,
      "search_radius": 50,
      "sigma_z": 4.07,
      "turn_penalty_factor": 0
    },
    "grid": {
      "cache_size": 100240,
      "size": 500
    },
    "logging": {
      "color": true,
      "file_name": "path_to_some_file.log",
      "type": "std_out"
    },
    "mode": "auto",
    "multimodal": {
      "turn_penalty_factor": 70
    },
    "pedestrian": {
      "search_radius": 50,
      "turn_penalty_factor": 100
    },
    "service": {
      "proxy": "ipc:///tmp/meili"
    },
    "verbose": false
  },
  "mjolnir": {
    "admin": "/data/valhalla/admins.sqlite",
    "concurrency": 4,
    "data_processing": {
      "allow_alt_name": false,
      "apply_country_overrides": true,
      "grid_divisions_within_tile": 32,
      "infer_internal_intersections": true,
      "infer_turn_channels": true,
      "scan_tar": false,
      "use_admin_db": true,
      "use_direction_on_ways": false,
      "use_rest_area": false,
      "use_urban_tag": false
    },
    "global_synchronized_cache": false,
    "hierarchy": true,
    "id_table_size": 1300000000,
    "import_bike_share_stations": false,
    "include_bicycle": true,
    "include_construction": false,
    "include_driveways": true,
    "include_driving": true,
    "include_pedestrian": true,
    "include_platforms": false,
    "landmarks": "/data/valhalla/landmarks.sqlite",
    "logging": {
      "color": true,
      "file_name": "path_to_some_file.log",
      "type": "std_out"
    },
    "lru_mem_cache_hard_control": false,
    "max_cache_size": 1000000000,
    "max_concurrent_reader_users": 1,
    "reclassify_links": true,
    "shortcuts": true,
    "tile_dir": "/data/valhalla/tiles/current",
    "tile_extract": "/data/valhalla/tiles.tar",
    "timezone": "/data/valhalla/timezones.sqlite",
    "traffic_extract": "/data/valhalla/traffic.tar",
    "transit_dir": "/data/valhalla/transit_tiles",
    "transit_feeds_dir": "/data/valhalla/gtfs_feeds",
    "transit_pbf_limit": 20000,
    "use_lru_mem_cache": false,
    "use_simple_mem_cache": false
  },
  "odin": {
    "logging": {
      "color": true,
      "file_name": "path_to_some_file.log",
      "type": "std_out"
    },
    "markup_formatter": {
      "markup_enabled": false,
      "phoneme_format": "<TEXTUAL_STRING> (<span class=<QUOTES>phoneme<QUOTES>>/<VERBAL_STRING>/</span>)"
    },
    "service": {
      "proxy": "ipc:///tmp/odin"
    }
  },
  "service_limits": {
    "allow_hard_exclusions": false,
    "auto": {
      "max_distance": 5000000.0,
      "max_locations": 20,
      "max_matrix_distance": 400000.0,
      "max_matrix_location_pairs": 2500
    },
    "bicycle": {
      "max_distance": 500000.0,
      "max_locations": 50,
      "max_matrix_distance": 200000.0,
      "max_matrix_location_pairs": 2500
    },
    "bikeshare": {
      "max_distance": 500000.0,
      "max_locations": 50,
      "max_matrix_distance": 200000.0,
      "max_matrix_location_pairs": 2500
    },
    "bus": {
      "max_distance": 5000000.0,
      "max_locations": 50,
      "max_matrix_distance": 400000.0,
      "max_matrix_location_pairs": 2500
    },
    "centroid": {
      "max_distance": 200000.0,
      "max_locations": 5
    },
    "hierarchy_limits": {
      "allow_modification": false,
      "bidirectional_astar": {
        "max_allowed_up_transitions": {
          "1": 400,
          "2": 100
        },
        "max_expand_within_distance": {
          "0": 100000000.0,
          "1": 20000,
          "2": 5000
        }
      },
      "costmatrix": {
        "max_allowed_up_transitions": {
          "1": 400,
          "2": 100
        }
      },
      "unidirectional_astar": {
        "max_allowed_up_transitions": {
          "1": 400,
          "2": 100
        },
        "max_expand_within_distance": {
          "0": 100000000.0,
          "1": 100000,
          "2": 5000
        }
      }
    },
    "isochrone": {
      "max_contours": 4,
      "max_distance": 25000.0,
      "max_distance_contour": 200,
      "max_locations": 1,
      "max_time_contour": 120
    },
    "max_alternates": 2,
    "max_distance_disable_hierarchy_culling": 0,
    "max_exclude_locations": 50,
    "max_exclude_polygons_length": 10000,
    "max_radius": 200,
    "max_reachability": 100,
    "max_timedep_distance": 500000,
    "max_timedep_distance_matrix": 0,
    "motor_scooter": {
      "max_distance": 500000.0,
      "max_locations": 50,
      "max_matrix_distance": 200000.0,
      "max_matrix_location_pairs": 2500
    },
    "motorcycle": {
      "max_distance": 500000.0,
      "max_locations": 50,
      "max_matrix_distance": 200000.0,
      "max_matrix_location_pairs": 2500
    },
    "multimodal": {
      "max_distance": 500000.0,
      "max_locations": 50,
      "max_matrix_distance": 0.0,
      "max_matrix_location_pairs": 0
    },
    "pedestrian": {
      "max_distance": 250000.0,
      "max_locations": 50,
      "max_matrix_distance": 200000.0,
      "max_matrix_location_pairs": 2500,
      "max_transit_walking_distance": 10000,
      "min_transit_walking_distance": 1
    },
    "skadi": {
      "max_shape": 750000,
      "min_resample": 10.0
    },
    "status": {
      "allow_verbose": false
    },
    "taxi": {
      "max_distance": 5000000.0,
      "max_locations": 20,
      "max_matrix_distance": 400000.0,
      "max_matrix_location_pairs": 2500
    },
    "trace": {
      "max_alternates": 3,
      "max_alternates_shape": 100,
      "max_distance": 200000.0,
      "max_gps_accuracy": 100.0,
      "max_search_radius": 100.0,
      "max_shape": 16000
    },
    "transit": {
      "max_distance": 500000.0,
      "max_locations": 50,
      "max_matrix_distance": 200000.0,
      "max_matrix_location_pairs": 2500
    },
    "truck": {
      "max_distance": 5000000.0,
      "max_locations": 20,
      "max_matrix_distance": 400000.0,
      "max_matrix_location_pairs": 2500
    }
  },
  "statsd": {
    "port": 8125,
    "prefix": "valhalla"
  },
  "thor": {
    "bidirectional_astar": {
      "hierarchy_limits": {
        "expand_within_distance": {
          "0": 100000000.0,
          "1": 20000,
          "2": 5000
        },
        "max_up_transitions": {
          "1": 400,
          "2": 100
        }
      }
    },
    "clear_reserved_memory": false,
    "costmatrix": {
      "allow_second_pass": false,
      "check_reverse_connection": true,
      "hierarchy_limits": {
        "max_up_transitions": {
          "1": 400,
          "2": 100
        }
      },
      "max_iterations": 2800,
      "max_reserved_locations": 25
    },
    "extended_search": false,
    "logging": {
      "color": true,
      "file_name": "path_to_some_file.log",
      "long_request": 110.0,
      "type": "std_out"
    },
    "max_reserved_labels_count_astar": 2000000,
    "max_reserved_labels_count_bidir_astar": 1000000,
    "max_reserved_labels_count_bidir_dijkstras": 2000000,
    "max_reserved_labels_count_dijkstras": 4000000,
    "service": {
      "proxy": "ipc:///tmp/thor"
    },
    "source_to_target_algorithm": "select_optimal",
    "unidirectional_astar": {
      "hierarchy_limits": {
        "expand_within_distance": {
          "0": 100000000.0,
          "1": 100000,
          "2": 5000
        },
        "max_up_transitions": {
          "1": 400,
          "2": 100
        }
      }
    }
  }
}
EOF

# ------------------------------
# 7️⃣ Valhalla update script
# ------------------------------
cat > "$BASE/scripts/update-valhalla.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

BASE="${BASE:-$HOME/valhalla}"
TILES="$BASE/tiles"
OSM="$BASE/osm"
OSM_FILE="$OSM/great-britain-latest.osm.pbf"
TMP_OSM_FILE="$OSM_FILE.tmp"
DATE=$(date +%Y_%m_%d_%H%M)
NEW_TILES="$TILES/tiles_$DATE"
NEW_TILE_TAR="$BASE/tiles_$DATE.tar"
# Live traffic speeds, one slot per road edge of this tileset. It must be rebuilt with every new tileset:
# edge numbering changes, and a traffic file from an older build would put speeds on the wrong roads.
NEW_TRAFFIC_TAR="$BASE/traffic_$DATE.tar"
IMG="ghcr.io/valhalla/valhalla:latest"
TMP_CONFIG="$BASE/valhalla.build.json"

# Never leave a half-downloaded 2 GB .tmp behind if the download or a later step fails.
trap 'rm -f "$TMP_OSM_FILE"' EXIT

mkdir -p "$TILES" "$OSM"

REMOTE_MD5=$(curl -fsSL https://download.geofabrik.de/europe/great-britain-latest.osm.pbf.md5 | awk '{print $1}')
echo "Remote osm md5: $REMOTE_MD5"

LOCAL_MD5=$(md5sum "$OSM_FILE" 2>/dev/null | cut -d' ' -f1 || true)
echo "Local osm md5: ${LOCAL_MD5:-<missing>}"

if [ -n "${LOCAL_MD5:-}" ] && [ "$REMOTE_MD5" = "$LOCAL_MD5" ]; then
  # A server set up before live traffic has tiles but no traffic file: build both once from the same extract.
  if [ -e "$BASE/traffic.tar" ]; then
    echo "▶ OSM unchanged, skipping rebuild"
    exit 0
  fi
  echo "▶ OSM unchanged but there is no traffic file yet, rebuilding tiles with traffic..."
else
  # Download beside the live file, verify it, then swap it in with an atomic mv.
  # Anything reading $OSM_FILE (e.g. the Planetiler build) only ever sees a complete extract.
  echo "▶ Downloading new UK OSM extract..."
  wget -q -O "$TMP_OSM_FILE" https://download.geofabrik.de/europe/great-britain-latest.osm.pbf

  DOWNLOADED_MD5=$(md5sum "$TMP_OSM_FILE" | cut -d' ' -f1)
  echo "Downloaded osm md5: $DOWNLOADED_MD5"

  if [ "$DOWNLOADED_MD5" != "$REMOTE_MD5" ]; then
    echo "❌ Downloaded OSM MD5 does not match Geofabrik"
    exit 1
  fi

  mv "$TMP_OSM_FILE" "$OSM_FILE"
fi

mkdir -p "$NEW_TILES"

jq \
  --arg dir "/data/valhalla/tiles/$(basename "$NEW_TILES")" \
  --arg extract "/data/valhalla/$(basename "$NEW_TILE_TAR")" \
  --arg traffic "/data/valhalla/$(basename "$NEW_TRAFFIC_TAR")" \
  '
  .mjolnir.tile_dir = $dir
  | .mjolnir.tile_extract = $extract
  | .mjolnir.traffic_extract = $traffic
  ' \
  "$BASE/valhalla.json" > "$TMP_CONFIG"

docker pull "$IMG" > /dev/null

echo "▶ Building tiles in $NEW_TILES"

docker run --rm \
  -v "$BASE:/data/valhalla" \
  "$IMG" \
  valhalla_build_tiles \
  -c /data/valhalla/valhalla.build.json \
  /data/valhalla/osm/great-britain-latest.osm.pbf

# --with-traffic also writes the traffic file: an empty speed slot for every road edge, which the dispatch
# app fills with live HERE speeds and closures.
docker run --rm \
  -v "$BASE:/data/valhalla" \
  "$IMG" \
  valhalla_build_extract \
  -c /data/valhalla/valhalla.build.json \
  --with-traffic

# The dispatch app's traffic job runs as this cron user and writes live speeds into the file, which the
# container created as root, so hand it over from inside the container.
docker run --rm \
  -v "$BASE:/data/valhalla" \
  --entrypoint chown \
  "$IMG" \
  "$(id -u):$(id -g)" "/data/valhalla/$(basename "$NEW_TRAFFIC_TAR")"

ln -sfn "$(basename "$NEW_TILES")" "$TILES/current"
ln -sfn "$(basename "$NEW_TILE_TAR")" "$BASE/tiles.tar"
ln -sfn "$(basename "$NEW_TRAFFIC_TAR")" "$BASE/traffic.tar"

cd "$BASE"
docker compose restart valhalla

rm -f "$TMP_CONFIG"

echo "✅ Valhalla updated with ZERO downtime"
EOF

chmod +x "$BASE/scripts/update-valhalla.sh"

# ------------------------------
# 8️⃣ PMTiles build script
# ------------------------------
cat > "$BASE/scripts/update-maptiles.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

BASE="${BASE:-$HOME/valhalla}"
OSM_FILE="$BASE/osm/great-britain-latest.osm.pbf"
PLANETILER_DIR="$BASE/planetiler"
PLANETILER_JAR="$PLANETILER_DIR/planetiler.jar"
PMTILES_DIR="$BASE/pmtiles"
OUTPUT_FILE="$PMTILES_DIR/uk.pmtiles"
BUILD_FILE="$PMTILES_DIR/uk.building.pmtiles"

# A complete Great Britain build is ~1.5 GB. Builds from a truncated extract came out at 260–360 MB
# with most roads and buildings missing, so refuse to publish anything below this size.
MIN_BYTES="${MIN_BYTES:-1000000000}"

# rclone / Cloudflare R2 destination.
# Override these in cron/environment if your names differ.
RCLONE_REMOTE="${RCLONE_REMOTE:-cloudflare}"
R2_BUCKET="${R2_BUCKET:-main}"
R2_OBJECT="${R2_OBJECT:-maps/uk.pmtiles}"
R2_DEST="${RCLONE_REMOTE}:${R2_BUCKET}/${R2_OBJECT}"

trap 'rm -f "$BUILD_FILE"' EXIT

mkdir -p "$PLANETILER_DIR" "$PMTILES_DIR"

if [ ! -f "$OSM_FILE" ]; then
  echo "❌ OSM file not found: $OSM_FILE"
  exit 1
fi

if [ ! -f "$PLANETILER_JAR" ]; then
  echo "❌ Planetiler JAR not found: $PLANETILER_JAR"
  exit 1
fi

if ! command -v rclone &> /dev/null; then
  echo "❌ rclone is not installed"
  exit 1
fi

if ! rclone listremotes | grep -Fxq "${RCLONE_REMOTE}:"; then
  echo "❌ rclone remote '${RCLONE_REMOTE}' is not configured"
  echo "   Run: rclone config"
  exit 1
fi

echo "▶ Building weekly PMTiles archive..."
echo "   OSM:    $OSM_FILE"
echo "   Output: $OUTPUT_FILE"

# Keep Planetiler's supplementary OpenMapTiles source downloads under
# $BASE/planetiler/data so they persist between weekly builds.
cd "$PLANETILER_DIR"

# Build to a separate file so a failed or rejected build never replaces the last good uk.pmtiles.
java -Xmx48g \
  -jar "$PLANETILER_JAR" \
  --download \
  --osm-path="$OSM_FILE" \
  --output="$BUILD_FILE" \
  --output-format=pmtiles \
  --maxzoom=14 \
  --threads=8 \
  --force

if [ ! -s "$BUILD_FILE" ]; then
  echo "❌ PMTiles build failed: output file missing or empty"
  exit 1
fi

SIZE=$(stat -c %s "$BUILD_FILE")
if [ "$SIZE" -lt "$MIN_BYTES" ]; then
  echo "❌ PMTiles archive is only $SIZE bytes (expected at least $MIN_BYTES)."
  echo "   The OSM extract was probably incomplete. Not uploading; the live map is unchanged."
  exit 1
fi

mv "$BUILD_FILE" "$OUTPUT_FILE"

echo "✅ PMTiles build complete"
ls -lh "$OUTPUT_FILE"

echo "▶ Uploading PMTiles to Cloudflare R2..."
echo "   Destination: $R2_DEST"

rclone copyto "$OUTPUT_FILE" "$R2_DEST" --s3-no-check-bucket

echo "✅ PMTiles uploaded to Cloudflare R2"
EOF

chmod +x "$BASE/scripts/update-maptiles.sh"

# ------------------------------
# 9️⃣ Cleanup script
# ------------------------------
cat > "$BASE/scripts/cleanup-valhalla.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

BASE="${BASE:-/root/valhalla}"
TILES="$BASE/tiles"

mkdir -p "$TILES"

echo "▶ Cleaning old Valhalla tile directories..."
find "$TILES" -maxdepth 1 -mindepth 1 -type d -name 'tiles_*' ! -name "$(readlink -f "$TILES/current" 2>/dev/null | xargs -r basename)" -printf '%T@ %p\n' \
  | sort -nr \
  | awk 'NR>2 {print $2}' \
  | xargs -r rm -rf

echo "▶ Cleaning old Valhalla tile archives..."
CURRENT_TAR="$(readlink -f "$BASE/tiles.tar" 2>/dev/null | xargs -r basename || true)"

find "$BASE" -maxdepth 1 -type f -name 'tiles_*.tar' ! -name "${CURRENT_TAR:-}" -printf '%T@ %p\n' \
  | sort -nr \
  | awk 'NR>2 {print $2}' \
  | xargs -r rm -f

# Each traffic file belongs to one tileset, so keep as many as tile archives: the current one and two older.
echo "▶ Cleaning old Valhalla traffic archives..."
CURRENT_TRAFFIC="$(readlink -f "$BASE/traffic.tar" 2>/dev/null | xargs -r basename || true)"

find "$BASE" -maxdepth 1 -type f -name 'traffic_*.tar' ! -name "${CURRENT_TRAFFIC:-}" -printf '%T@ %p\n' \
  | sort -nr \
  | awk 'NR>2 {print $2}' \
  | xargs -r rm -f

echo "✅ Cleanup complete"
EOF

chmod +x "$BASE/scripts/cleanup-valhalla.sh"

# ------------------------------
# 🔟 First build
# ------------------------------
# Same lock as the cron jobs, so re-running this bootstrap can't overlap a scheduled build.
cd "$BASE"
as_docker docker compose up -d
as_docker flock "$BASE/build.lock" env BASE="$BASE" "$BASE/scripts/update-valhalla.sh"

if rclone listremotes 2>/dev/null | grep -Fxq "cloudflare:"; then
  flock "$BASE/build.lock" env BASE="$BASE" "$BASE/scripts/update-maptiles.sh"
else
  echo "⚠ rclone remote 'cloudflare' is not configured yet."
  echo "  Run: rclone config"
  echo "  Then run: flock $BASE/build.lock $BASE/scripts/update-maptiles.sh"
fi

# ------------------------------
# 1️⃣1️⃣ User cron: routing (daily 04:00) and map tiles (Sunday 05:00)
# ------------------------------
# Run this bootstrap as the same user whose crontab runs the dispatch app's `php artisan schedule:run`:
# update-valhalla.sh gives the traffic file to the user it runs as, and the app's traffic jobs write to it.
(
  crontab -l 2>/dev/null \
    | grep -v 'update-valhalla.sh' \
    | grep -v 'update-maptiles.sh' \
    || true

  # Shared lock prevents the Valhalla and Planetiler builds running together.
  echo "0 4 * * * flock $BASE/build.lock env BASE=$BASE $BASE/scripts/update-valhalla.sh >> $BASE/valhalla-update.log 2>&1"

  # Weekly PMTiles rebuild: Sunday at 05:00, one hour after the routing cron.
  # If the 04:00 routing build (and its OSM download) is still running, this waits for the same lock.
  echo "0 5 * * 0 flock $BASE/build.lock env BASE=$BASE RCLONE_REMOTE=cloudflare R2_BUCKET=main R2_OBJECT=maps/uk.pmtiles $BASE/scripts/update-maptiles.sh >> $BASE/maptiles-update.log 2>&1"
) | crontab -

echo "▶ Routing cron scheduled daily at 04:00; PMTiles cron Sundays at 05:00"

# ------------------------------
# 1️⃣2️⃣ Root cron for cleanup (04:30 daily)
# ------------------------------
# Also takes the build lock, so it never deletes tiles while a routing build is still writing them.
(
  sudo crontab -l 2>/dev/null | grep -v 'cleanup-valhalla.sh' || true
  echo "30 4 * * * flock $BASE/build.lock env BASE=$BASE $BASE/scripts/cleanup-valhalla.sh >> $BASE/valhalla-cleanup.log 2>&1"
) | sudo crontab -

echo "✅ Valhalla UK + Planetiler installed and running"
echo "➡ API: http://localhost:8002/route (localhost only)"
echo "➡ PMTiles: $BASE/pmtiles/uk.pmtiles"
echo "➡ Routing cron: daily at 04:00 (rebuilds tiles.tar and traffic.tar together)"
echo "➡ PMTiles cron: Sunday at 05:00"
echo "➡ R2 upload default: cloudflare:main/maps/uk.pmtiles"
echo "⚠ Configure the rclone remote named cloudflare before the first scheduled PMTiles upload: rclone config"
echo ""
echo "➡ Live traffic: set these in the dispatch app's .env:"
echo "     VALHALLA_TILE_EXTRACT=$BASE/tiles.tar"
echo "     VALHALLA_TRAFFIC_EXTRACT=$BASE/traffic.tar"
echo "     LIVE_TRAFFIC_ENABLED=true"
echo "     HERE_API_KEY=<your HERE key>"
