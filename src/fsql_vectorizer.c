/* src/fsql_vectorizer.c: background vectorizer: registry + queue +
 * per-table enqueue triggers + claim loop, and the fractal_embed()
 * embedding entry point.
 *
 * SPDX-License-Identifier: Apache-2.0
 * SPDX-FileCopyrightText: 2026 Daniel Gardiner d/b/a FractalSQLabs
 *
 * Implements the Vectorizer section (fractal_vectorizers,
 * fractal_vectorizer_queue, fractal_vectorizer_rate_window, the
 * enqueue trigger, and the fractal_vectorizer_create/pause/resume/
 * drop/process_queue functions) plus the C-level fractal_embed()
 * entry point. Configuration reaches the reasoning plugin as
 * FSQL_REASONING_HTTP_* environment variables through
 * fsql_reasoning_generate()'s tier mechanism (here the
 * FSQL_REASONING_TIER_EMBED env block), never through the per-call
 * context JSON, which the plugin embeds into the prompt as data.
 *
 * Design notes:
 *
 *   - Registry/queue/rate-window state lives in TEMP tables/triggers/
 *     view created lazily on first vectorizer call. TEMP objects live
 *     in the connection-private `temp` namespace, so they neither
 *     pollute the user's schema nor leak between connections. Since a
 *     TEMP table is visible to exactly one connection, the claim
 *     transaction's BEGIN IMMEDIATE + busy_timeout is belt-and-braces
 *     rather than a correctness requirement.
 *   - Timestamps are stored as epoch-second INTEGERs
 *     (CAST(strftime('%s','now') AS INTEGER)); stale_after is a plain
 *     seconds INTEGER.
 *   - The enqueue trigger fires on every UPDATE: SQLite parses trigger
 *     UPDATE OF but ignores it.
 *   - The enqueue trigger dedupes with NOT EXISTS instead of an
 *     upsert against the partial unique index: upsert-inside-trigger
 *     support is version-sensitive in SQLite, and the two forms are
 *     semantically identical over these private tables. The backfill
 *     insert keeps the ON CONFLICT form against that index.
 *   - A permanently bad row is marked 'failed' and retrying stops (no
 *     attempts column, no retry cap, no other 'error' status).
 *   - fractal_embed() returns the canonical fractal_vector BLOB (see
 *     fsql_vector.h), since SQLite has no array type, and the BLOB
 *     convention is this extension's vector representation everywhere
 *     else.
 *   - The embed endpoint/model reach the plugin as
 *     FSQL_REASONING_HTTP_* environment variables via
 *     fsql_reasoning_generate()'s FSQL_REASONING_TIER_EMBED tier
 *     (fsql_reasoning.c applies the embed env block before the
 *     plugin's init, with no per-call context keys, which the plugin
 *     would only embed into the prompt as data).
 * Identifier safety: every piece of caller-supplied text that reaches
 * a string-built SQL statement is validated (alnum + underscore +
 * internal dots per segment, no leading digit) and double-quoted
 * before interpolation; everything else is bound parameters. Scratch
 * buffers are freed on all paths. Pure C11, no VLAs.
 */

#include <sqlite3ext.h>

#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fsql_sqlite_internal.h"
#include "fractalsql_parse.h"

SQLITE_EXTENSION_INIT3

/* ------------------------------------------------------------------ */
/* Constants                                                           */
/* ------------------------------------------------------------------ */

/* DoS bound for fsql_parse_embedding_array()'s cap: generous headroom
 * above any real embedding model, small enough to bound a buggy
 * plugin response. Also comfortably below FSQL_VEC_MAX_DIM, so the
 * canonical BLOB encoding below cannot overflow the u16 dim field. */
#define FSQLV_MAX_EMBED_DIM      16384

#define FSQLV_DEFAULT_BATCH      100
#define FSQLV_MAX_BATCH          100000
#define FSQLV_DEFAULT_STALE_SECS 600     /* 10 minutes                 */
#define FSQLV_CLAIM_BUSY_MS      5000    /* BEGIN IMMEDIATE wait       */

/* Bound on one row's error text copied into the queue. */
#define FSQLV_ERR_MAX            512

/* Scratch buffer for dynamically-built DDL/DML. Worst case: four
 * quoted identifiers (~66 chars each after validation) plus fixed
 * text: 2048 is comfortable. snprintf return values are checked so a
 * surprise truncation fails loudly instead of shipping truncated SQL. */
#define FSQLV_SQL_MAX            2048

/* ------------------------------------------------------------------ */
/* Error helper                                                        */
/* ------------------------------------------------------------------ */

/* err may be NULL; truncation is fine, messages are diagnostics. */
static void fsqlv_set_err(char *err, size_t err_cap,
                          const char *fmt, ...) {
    if (!err || err_cap == 0) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, err_cap, fmt, ap);
    va_end(ap);
}

/* sqlite3_exec wrapper that funnels the engine's message into the
 * caller's error buffer. */
static int fsqlv_exec(sqlite3 *db, const char *sql,
                      char *err, size_t err_cap) {
    char *msg = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &msg);
    if (rc != SQLITE_OK) {
        fsqlv_set_err(err, err_cap, "%s (%s)",
                      msg ? msg : sqlite3_errmsg(db), sql);
    }
    sqlite3_free(msg);
    return rc;
}

/* ------------------------------------------------------------------ */
/* Identifier validation + quoting                                     */
/* ------------------------------------------------------------------ */

/* One identifier character's class check: a segment's first character
 * may not be a digit. Returns 1 when allowed. */
static int fsqlv_seg_char_ok(char c, int first) {
    if (first)
        return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
    return c == '_' ||
           (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9');
}

/* Accept [A-Za-z_][A-Za-z0-9_]* segments joined by '.': schema-
 * qualified table names allowed, everything else rejected. `dots`
 * permits the internal dot (table names); column identifiers pass 0.
 * This is the ONLY gate between caller text and string-built SQL:
 * anything reaching interpolation below has been through here and is
 * then double-quoted, so no character that could escape the quoting
 * exists in the first place. */
static int fsqlv_ident_ok(const char *s, int dots) {
    if (!s || !*s) return 0;
    size_t total = 0;
    int seg_len = 0;
    int nseg = 1;
    for (const char *p = s; *p; p++) {
        if (*p == '.') {
            if (dots <= 0 || seg_len == 0) return 0;
            nseg++;
            if (nseg > 3) return 0;      /* [catalog.]schema.table max */
            seg_len = 0;
            continue;
        }
        if (!fsqlv_seg_char_ok(*p, seg_len == 0)) return 0;
        seg_len++;
        total++;
        if (seg_len > 63 || total > 256) return 0;   /* NAMEDATALEN-ish */
    }
    return seg_len > 0;
}

/* Append `"seg"` (validation already forbids quotes; the quoting keeps
 * even a future validator change safe). Returns the number of bytes
 * written, 0 on truncation. */
static size_t fsqlv_qseg(char *out, size_t cap, const char *seg) {
    size_t n = (size_t)snprintf(out, cap, "\"%s\"", seg);
    return (n < cap) ? n : 0;
}

/* Quote a validated dotted identifier into out ("a"."b"). Returns 0 on
 * success, -1 if it does not validate or does not fit. */
static int fsqlv_quote_ident(char *out, size_t cap, const char *ident,
                             int dots) {
    if (!fsqlv_ident_ok(ident, dots)) return -1;
    size_t used = 0;
    const char *p = ident;
    while (*p) {
        char raw[64];   /* fsqlv_ident_ok already caps each segment at 63 */
        char seg[80];
        size_t seglen = 0;
        for (; p[seglen] && p[seglen] != '.'; seglen++);
        if (seglen >= sizeof raw) return -1;
        memcpy(raw, p, seglen);
        raw[seglen] = '\0';
        size_t n = fsqlv_qseg(seg, sizeof seg, raw);
        if (n == 0) return -1;
        if (used + n + 2 >= cap) return -1;
        if (used > 0) out[used++] = '.';
        memcpy(out + used, seg, n);
        used += n;
        out[used] = '\0';
        p += seglen;
        if (*p == '.') p++;
    }
    return (used > 0) ? 0 : -1;
}

/* ------------------------------------------------------------------ */
/* Lazy schema (TEMP namespace, created on first vectorizer call)      */
/* ------------------------------------------------------------------ */

/* DDL for fractal_vectorizers / fractal_vectorizer_queue /
 * fractal_vectorizer_rate_window and the two queue indexes. The FK
 * to the vectorizer id is application-enforced as a cascade in
 * fractal_vectorizer_drop() (a TEMP table cannot reference a
 * main-schema table anyway). */
static const char *FSQLV_SCHEMA_SQL =
    "CREATE TEMP TABLE IF NOT EXISTS fractal_vectorizers ("
    "  id             INTEGER PRIMARY KEY,"
    "  source_table   TEXT NOT NULL,"
    "  source_pk_col  TEXT NOT NULL,"
    "  text_col       TEXT NOT NULL,"
    "  embedding_col  TEXT NOT NULL,"
    "  options        TEXT NOT NULL DEFAULT '{}',"
    "  enabled        INTEGER NOT NULL DEFAULT 1,"
    "  created_at     INTEGER NOT NULL DEFAULT "
    "                 (CAST(strftime('%s','now') AS INTEGER)),"
    "  UNIQUE (source_table, text_col, embedding_col)"
    ");"
    "CREATE TEMP TABLE IF NOT EXISTS fractal_vectorizer_queue ("
    "  id                    INTEGER PRIMARY KEY,"
    "  vectorizer_id         INTEGER NOT NULL,"
    "  source_pk_value       TEXT NOT NULL,"
    "  status                TEXT NOT NULL DEFAULT 'pending'"
    "                        CHECK (status IN "
    "                               ('pending','processing','done','failed')),"
    "  error                 TEXT,"
    "  created_at            INTEGER NOT NULL DEFAULT "
    "                        (CAST(strftime('%s','now') AS INTEGER)),"
    "  processing_started_at INTEGER,"
    "  updated_at            INTEGER NOT NULL DEFAULT "
    "                        (CAST(strftime('%s','now') AS INTEGER))"
    ");"
    "CREATE UNIQUE INDEX IF NOT EXISTS "
    "  temp.fractal_vectorizer_queue_pending_uniq"
    "  ON fractal_vectorizer_queue (vectorizer_id, source_pk_value)"
    "  WHERE status IN ('pending','processing');"
    "CREATE INDEX IF NOT EXISTS "
    "  temp.fractal_vectorizer_queue_pending_scan"
    "  ON fractal_vectorizer_queue (created_at) WHERE status = 'pending';"
    "CREATE TEMP TABLE IF NOT EXISTS fractal_vectorizer_rate_window ("
    "  vectorizer_id  INTEGER PRIMARY KEY,"
    "  window_start   INTEGER NOT NULL DEFAULT "
    "                 (CAST(strftime('%s','now') AS INTEGER)),"
    "  window_calls   INTEGER NOT NULL DEFAULT 0"
    ");"
    /* fractal_vectorizer_status view, written for stock SQLite:
     * last_failure_at via CASE-in-MAX, last_error via an ordered
     * scalar subquery. */
    "CREATE TEMP VIEW IF NOT EXISTS fractal_vectorizer_status AS "
    "SELECT v.id AS vectorizer_id, v.source_table, v.text_col, "
    "       v.embedding_col, v.enabled, q.status, COUNT(*) AS n, "
    "       MAX(CASE WHEN q.status='failed' THEN q.updated_at END) "
    "           AS last_failure_at, "
    "       (SELECT q2.error FROM fractal_vectorizer_queue q2 "
    "         WHERE q2.vectorizer_id = v.id AND q2.status = 'failed' "
    "         ORDER BY q2.updated_at DESC LIMIT 1) AS last_error "
    "FROM fractal_vectorizers v "
    "JOIN fractal_vectorizer_queue q ON q.vectorizer_id = v.id "
    "GROUP BY v.id, v.source_table, v.text_col, v.embedding_col, "
    "         v.enabled, q.status;";

static int fsqlv_ensure_schema(const FsqlState *st, char *err, size_t err_cap) {
    return fsqlv_exec(st->db, FSQLV_SCHEMA_SQL, err, err_cap);
}

/* ------------------------------------------------------------------ */
/* Embedding core (fractal_embed + the queue's per-row embed)          */
/* ------------------------------------------------------------------ */

/* One embedding call: validate the tier config, dispatch through the
 * reasoning plugin, parse the JSON float-array response, and encode it
 * as the canonical fractal_vector BLOB (u16 dim LE + u16 reserved +
 * float32 payload; see fsql_vector.h). On success returns 0 and sets
 * *out_blob to a sqlite3_malloc'd buffer the caller releases with
 * sqlite3_free(); on failure returns -1 with a message in `err` and
 * leaves *out_blob NULL. */
static int fsqlv_embed(FsqlState *st, const char *text,
                       unsigned char **out_blob, int *out_bytes,
                       char *err, size_t err_cap) {
    *out_blob = NULL;
    *out_bytes = 0;

    /* Config is per-connection SQL state, so the hint below names
     * fractal_config_set(). */
    if (!st->cfg.reasoning_plugin || !*st->cfg.reasoning_plugin) {
        fsqlv_set_err(err, err_cap,
                      "fractalsql: reasoning plugin not configured (set "
                      "fractal_config_set('reasoning_plugin', '/absolute/path'))");
        return -1;
    }
    /* No fallback to the chat http_url: a chat model is not a
     * substitute for a purpose-trained embedding model, and the two
     * live on different endpoint paths even on the same provider. */
    if (!st->cfg.http_embed_url || !*st->cfg.http_embed_url) {
        fsqlv_set_err(err, err_cap,
                      "fractal_embed: http_embed_url is not configured (set "
                      "fractal_config_set('http_embed_url', "
                      "'https://.../v1/embeddings'))");
        return -1;
    }

    /* Dispatch context is empty: embed configuration (endpoint, model,
     * embedding mode, token) reaches the plugin through the
     * FSQL_REASONING_TIER_EMBED tier's env block in fsql_reasoning.c
     * (the plugin embeds per-call context into the prompt as data, so
     * it must never carry config keys). */
    char *resp = NULL;
    int rc = fsql_reasoning_generate(st, FSQL_REASONING_TIER_EMBED,
                                     text, "{}", &resp, err, err_cap);
    if (rc != 0) return -1;

    double *vals = (double *)malloc(FSQLV_MAX_EMBED_DIM * sizeof(double));
    if (!vals) {
        free(resp);
        fsqlv_set_err(err, err_cap,
                      "fractalsql: out of memory parsing embedding response");
        return -1;
    }

    int n = fsql_parse_embedding_array(resp, vals, FSQLV_MAX_EMBED_DIM);
    if (n < 1) {
        fsqlv_set_err(err, err_cap,
                      "fractal_embed: could not parse embedding response "
                      "(raw: %.200s)",
                      (resp && *resp) ? resp : "(empty)");
        free(resp);
        free(vals);
        return -1;
    }
    free(resp);

    int nbytes = FSQL_VEC_HDRSZ + n * 4;
    unsigned char *blob = (unsigned char *)sqlite3_malloc(nbytes);
    if (!blob) {
        free(vals);
        fsqlv_set_err(err, err_cap, "fractalsql: out of memory");
        return -1;
    }
    blob[0] = (unsigned char)(n & 0xff);
    blob[1] = (unsigned char)((n >> 8) & 0xff);
    blob[2] = 0;
    blob[3] = 0;
    for (int i = 0; i < n; i++) {
        float f = (float)vals[i];
        memcpy(blob + FSQL_VEC_HDRSZ + (size_t)i * 4, &f, 4);
    }
    free(vals);

    *out_blob = blob;
    *out_bytes = nbytes;
    return 0;
}

/* fractal_embed(input TEXT) -> canonical fractal_vector BLOB. */
static void fsqlv_embed_fn(sqlite3_context *ctx, int argc,
                           sqlite3_value **argv) {
    (void)argc;
    FsqlState *st = (FsqlState *)sqlite3_user_data(ctx);
    FSQL_REFUSE_MODEL_IN_GENERATED_SQL(ctx, st, "fractal_embed");

    if (sqlite3_value_type(argv[0]) == SQLITE_NULL) {
        sqlite3_result_error(ctx, "fractal_embed: input must not be NULL",
                             -1);
        return;
    }
    const char *text = (const char *)sqlite3_value_text(argv[0]);
    if (!text) text = "";

    /* Same input-side bound the t2s tier enforces (FSQL_MAX_INPUT_BYTES):
     * the reasoning layer caps the RESPONSE, not the query, and an
     * uncapped embed streams arbitrarily large payloads at the
     * configured endpoint. */
    if (strlen(text) > FSQL_MAX_INPUT_BYTES) {
        sqlite3_result_error(ctx,
            "fractal_embed: input exceeds the 4 MiB limit", -1);
        return;
    }

    char err[FSQLV_ERR_MAX];
    err[0] = '\0';
    unsigned char *blob = NULL;
    int nbytes = 0;
    if (fsqlv_embed(st, text, &blob, &nbytes, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }
    sqlite3_result_blob(ctx, blob, nbytes, sqlite3_free);
}

/* ------------------------------------------------------------------ */
/* fractal_vectorizer_create                                           */
/* ------------------------------------------------------------------ */

/* The vectorizer is wired to its source table by TWO temp triggers
 * (AFTER INSERT + AFTER UPDATE OF text_col): SQLite's trigger grammar
 * has no combined insert-or-update event (trigger_event is DELETE |
 * INSERT | UPDATE [OF cols]; there is no OR slot). Both share the
 * same enqueue body; the NOT EXISTS dedupe inside it makes the
 * doubled firings cheap no-ops. The 'u' suffix keeps the names
 * distinct. */
static int fsqlv_drop_triggers(const FsqlState *st, sqlite3_int64 vid,
                               char *err, size_t err_cap) {
    char sql[FSQLV_SQL_MAX];
    snprintf(sql, sizeof sql,
             "DROP TRIGGER IF EXISTS \"fractal_vectorizer_trg_%lld\";",
             (long long)vid);
    if (fsqlv_exec(st->db, sql, err, err_cap) != 0) return -1;
    snprintf(sql, sizeof sql,
             "DROP TRIGGER IF EXISTS \"fractal_vectorizer_trg_%lldu\";",
             (long long)vid);
    return fsqlv_exec(st->db, sql, err, err_cap);
}

/* Builds and executes one enqueue trigger (`event` is the full
 * "AFTER ..." header text; `suffix` disambiguates the trigger name). */
static int fsqlv_create_trigger(const FsqlState *st, sqlite3_int64 vid,
                                const char *suffix, const char *event,
                                const char *qtbl, const char *qpk,
                                char *err, size_t err_cap) {
    char sql[FSQLV_SQL_MAX];
    int n = snprintf(sql, sizeof sql,
        "CREATE TEMP TRIGGER \"fractal_vectorizer_trg_%lld%s\" "
        "%s ON %s "
        "BEGIN "
        "INSERT INTO fractal_vectorizer_queue (vectorizer_id, source_pk_value) "
        "SELECT %lld, CAST(NEW.%s AS TEXT) "
        "WHERE (SELECT enabled FROM fractal_vectorizers WHERE id=%lld) "
        "AND NOT EXISTS ("
        "  SELECT 1 FROM fractal_vectorizer_queue "
        "  WHERE vectorizer_id=%lld "
        "    AND source_pk_value = CAST(NEW.%s AS TEXT) "
        "    AND status IN ('pending','processing'));"
        "END",
        (long long)vid, suffix, event, qtbl,
        (long long)vid, qpk, (long long)vid, (long long)vid, qpk);
    if (n <= 0 || (size_t)n >= sizeof sql) {
        fsqlv_set_err(err, err_cap,
            "fractalsql: internal error building trigger SQL");
        return -1;
    }
    return fsqlv_exec(st->db, sql, err, err_cap);
}

/* Shared cleanup for mid-flight failures so a failed create never
 * leaves a half-registered vectorizer behind. */
static void fsqlv_create_cleanup(const FsqlState *st, sqlite3_int64 vid) {
    fsqlv_drop_triggers(st, vid, NULL, 0);
    char sql[FSQLV_SQL_MAX];
    snprintf(sql, sizeof sql,
             "DELETE FROM fractal_vectorizer_queue WHERE vectorizer_id=%lld;",
             (long long)vid);
    sqlite3_exec(st->db, sql, NULL, NULL, NULL);
    snprintf(sql, sizeof sql,
             "DELETE FROM fractal_vectorizer_rate_window WHERE "
             "vectorizer_id=%lld;", (long long)vid);
    sqlite3_exec(st->db, sql, NULL, NULL, NULL);
    snprintf(sql, sizeof sql,
             "DELETE FROM fractal_vectorizers WHERE id=%lld;",
             (long long)vid);
    sqlite3_exec(st->db, sql, NULL, NULL, NULL);
}

/* Builds the `PRAGMA <schema>.table_info(<table>)` statement for
 * src_ident (PRAGMA's schema prefix and table name are two separate
 * slots; a dotted source_table splits into "schema".table_info
 * ("table")). qtbl is `"schema"."table"` as produced by
 * fsqlv_quote_ident(…, dots=1). Returns 0, or -1 with
 * "fractalsql: invalid identifier" in err. */
static int fsqlv_pragma_table_info_sql(const char *src_ident,
                                       const char *qtbl,
                                       char *sql, size_t sql_cap,
                                       char *err, size_t err_cap) {
    const char *dot = strrchr(src_ident, '.');
    if (!dot) {
        snprintf(sql, sql_cap, "PRAGMA main.table_info(%s)", qtbl);
        return 0;
    }
    /* Schema-qualified: qtbl is "schema"."table"; take the quoted
     * table (last quoted segment) and prefix the quoted schema. */
    const char *last = strrchr(qtbl, '"');       /* closing quote  */
    const char *first = strrchr(qtbl, '.');      /* before "table" */
    if (!last || !first || first >= last || last - first < 3) {
        fsqlv_set_err(err, err_cap, "fractalsql: invalid identifier");
        return -1;
    }
    char qschema[80];
    size_t slen = (size_t)(dot - src_ident);
    if (slen >= sizeof qschema - 2) {
        fsqlv_set_err(err, err_cap, "fractalsql: invalid identifier");
        return -1;
    }
    qschema[0] = '"';
    memcpy(qschema + 1, src_ident, slen);   /* validated: no quotes */
    qschema[1 + slen] = '"';
    qschema[2 + slen] = '\0';
    snprintf(sql, sql_cap, "PRAGMA %s.table_info(%s)",
             qschema, first + 1);
    return 0;
}

/* Steps the table_info result, counting PK columns (pk column 1-based
 * position within the PK, 0 = not part of it) and capturing the name
 * of the last first-position PK column. Returns 0 on success
 * (pk_col filled), -1 with a message in err for a too-long PK name or
 * an engine error. */
static int fsqlv_scan_pk(sqlite3 *db, sqlite3_stmt *stmt,
                         char *pk_col, size_t pk_cap,
                         char *err, size_t err_cap) {
    int npk = 0;
    int rc;
    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        int is_pk = sqlite3_column_int(stmt, 5);
        if (is_pk <= 0) continue;
        npk++;
        if (is_pk != 1) continue;
        const char *name = (const char *)sqlite3_column_text(stmt, 1);
        if (!name) continue;
        int pn = snprintf(pk_col, pk_cap, "%s", name);
        if (pn < 0 || (size_t)pn >= pk_cap) {
            sqlite3_finalize(stmt);
            fsqlv_set_err(err, err_cap,
                "fractal_vectorizer_create: primary key column "
                "name is longer than %d characters",
                (int)pk_cap - 1);
            return -1;
        }
    }
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE) {
        fsqlv_set_err(err, err_cap, "fractal_vectorizer_create: %s",
                      sqlite3_errmsg(db));
        return -1;
    }
    return npk;
}

/* Find the source table's single-column PRIMARY KEY via PRAGMA
 * table_info's pk column (1-based position within the PK, 0 = not
 * part of it). Returns 0 on success (pk_col filled), -1 with a
 * message in err for a missing table, composite PK, or no PK:
 * composite and missing-PK tables have no single generic value to
 * key the queue on, and there is no rowid fallback. */
static int fsqlv_find_pk(const FsqlState *st, const char *src_ident,
                         char *pk_col, size_t pk_cap,
                         char *err, size_t err_cap) {
    char qtbl[600];
    if (fsqlv_quote_ident(qtbl, sizeof qtbl, src_ident, 1) != 0) {
        fsqlv_set_err(err, err_cap, "fractalsql: invalid identifier");
        return -1;
    }

    char sql[768];
    if (fsqlv_pragma_table_info_sql(src_ident, qtbl, sql, sizeof sql,
                                    err, err_cap) != 0) {
        return -1;
    }

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(st->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        fsqlv_set_err(err, err_cap,
                      "fractal_vectorizer_create: source table \"%s\" does "
                      "not exist (%s)", src_ident, sqlite3_errmsg(st->db));
        return -1;
    }

    int npk = fsqlv_scan_pk(st->db, stmt, pk_col, pk_cap, err, err_cap);
    if (npk < 0) return -1;

    if (npk != 1) {
        /* A plain rowid table deliberately does NOT fall back to
         * rowid: the PK is what makes the queue key stable across
         * re-writes. */
        fsqlv_set_err(err, err_cap,
                      "fractal_vectorizer_create: %s has no single-column "
                      "primary key (composite and missing-PK tables are not "
                      "supported in v1)", src_ident);
        return -1;
    }
    return 0;
}

/* Checks that the text and embedding columns exist in the source
 * table, using the same PRAGMA table_info introspection the
 * primary-key check uses (column names match the way SQLite matches
 * them, case-insensitively). Returns 0 when both exist, -1 with a
 * message in err naming the missing column and the table. */
static int fsqlv_check_columns(const FsqlState *st, const char *src_ident,
                               const char *tcol, const char *ecol,
                               char *err, size_t err_cap) {
    char qtbl[600];
    if (fsqlv_quote_ident(qtbl, sizeof qtbl, src_ident, 1) != 0) {
        fsqlv_set_err(err, err_cap, "fractalsql: invalid identifier");
        return -1;
    }

    char sql[768];
    if (fsqlv_pragma_table_info_sql(src_ident, qtbl, sql, sizeof sql,
                                    err, err_cap) != 0) {
        return -1;
    }

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(st->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        fsqlv_set_err(err, err_cap,
                      "fractal_vectorizer_create: source table \"%s\" does "
                      "not exist (%s)", src_ident, sqlite3_errmsg(st->db));
        return -1;
    }

    int have_t = 0, have_e = 0;
    int rc;
    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        const char *name = (const char *)sqlite3_column_text(stmt, 1);
        if (!name) continue;
        if (!have_t && sqlite3_stricmp(name, tcol) == 0) have_t = 1;
        if (!have_e && sqlite3_stricmp(name, ecol) == 0) have_e = 1;
        if (have_t && have_e) break;
    }
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE && rc != SQLITE_ROW) {
        fsqlv_set_err(err, err_cap, "fractal_vectorizer_create: %s",
                      sqlite3_errmsg(st->db));
        return -1;
    }

    if (!have_t) {
        fsqlv_set_err(err, err_cap,
                      "fractal_vectorizer_create: column \"%s\" does not "
                      "exist in table \"%s\"", tcol, src_ident);
        return -1;
    }
    if (!have_e) {
        fsqlv_set_err(err, err_cap,
                      "fractal_vectorizer_create: column \"%s\" does not "
                      "exist in table \"%s\"", ecol, src_ident);
        return -1;
    }
    return 0;
}

/* A vectorizer's caller-supplied columns and their validated, quoted
 * forms, shared by the create path and the per-row queue processor
 * (the two buffers a dotted table name needs plus the two column
 * names). */
typedef struct FsqlvCols {
    const char *src;
    const char *tcol;
    const char *ecol;
} FsqlvCols;

typedef struct FsqlvQuoted {
    char src[600];   /* quoted table, possibly schema-qualified    */
    char tcol[80];
    char ecol[80];
    char pk[80];
} FsqlvQuoted;

/* An optional SQL argument as text (NULL when the argument is absent
 * or SQL NULL, `dflt` otherwise). */
static const char *fsqlv_arg(int argc, sqlite3_value **argv, int i,
                             const char *dflt) {
    return (argc > i && sqlite3_value_type(argv[i]) != SQLITE_NULL)
         ? (const char *)sqlite3_value_text(argv[i]) : dflt;
}

/* Validates and quotes the source table and both column names.
 * Returns 0, or -1 with q untouched on an invalid identifier (the
 * caller owns the error message). */
static int fsqlv_quote_cols(const FsqlvCols *c, FsqlvQuoted *q) {
    if (fsqlv_quote_ident(q->src, sizeof q->src, c->src, 1) != 0 ||
        fsqlv_quote_ident(q->tcol, sizeof q->tcol, c->tcol, 0) != 0 ||
        fsqlv_quote_ident(q->ecol, sizeof q->ecol, c->ecol, 0) != 0) {
        return -1;
    }
    return 0;
}

/* Duplicate-vectorizer lookup: returns 1 with *existing set when the
 * same (source_table, text_col, embedding_col) triple is registered,
 * 0 when none is, -1 when the lookup itself failed (TEMP tables are
 * connection-private, so there is no TOCTOU window either way). */
static int fsqlv_find_dup(const FsqlState *st, const FsqlvCols *c,
                          sqlite3_int64 *existing) {
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(st->db,
            "SELECT id FROM fractal_vectorizers "
            "WHERE source_table=?1 AND text_col=?2 AND embedding_col=?3",
            -1, &stmt, NULL) != SQLITE_OK) {
        return -1;
    }
    sqlite3_bind_text(stmt, 1, c->src, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, c->tcol, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, c->ecol, -1, SQLITE_TRANSIENT);
    int found = (sqlite3_step(stmt) == SQLITE_ROW) ? 1 : 0;
    if (found) *existing = sqlite3_column_int64(stmt, 0);
    sqlite3_finalize(stmt);
    return found;
}

/* Inserts the registry row (the raw, already-validated pk_col is
 * stored, not the quoted form). Returns 0 with *vid_out set, or -1
 * with a message in err. */
static int fsqlv_insert_registry(const FsqlState *st, const FsqlvCols *c,
                                 const char *pk_col, const char *opts,
                                 sqlite3_int64 *vid_out,
                                 char *err, size_t err_cap) {
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(st->db,
            "INSERT INTO fractal_vectorizers "
            "(source_table, source_pk_col, text_col, embedding_col, options) "
            "VALUES (?1, ?2, ?3, ?4, ?5)",
            -1, &stmt, NULL) != SQLITE_OK) {
        fsqlv_set_err(err, err_cap, "fractal_vectorizer_create: %s",
                      sqlite3_errmsg(st->db));
        return -1;
    }
    sqlite3_bind_text(stmt, 1, c->src, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, pk_col, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, c->tcol, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, c->ecol, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 5, opts, -1, SQLITE_TRANSIENT);
    if (sqlite3_step(stmt) != SQLITE_DONE) {
        fsqlv_set_err(err, err_cap, "fractal_vectorizer_create: %s",
                      sqlite3_errmsg(st->db));
        sqlite3_finalize(stmt);
        return -1;
    }
    sqlite3_finalize(stmt);
    *vid_out = sqlite3_last_insert_rowid(st->db);
    return 0;
}

/* Installs the registry row's two AFTER triggers: INSERT plus UPDATE
 * OF text_col (see fsqlv_drop_triggers above for why it isn't one
 * combined trigger). The enabled-check in the SELECT makes a paused
 * (or deleted) registry row a no-op rather than an error. Returns 0,
 * or -1 with a message in err. */
static int fsqlv_create_triggers(const FsqlState *st, sqlite3_int64 vid,
                                 const char *qtbl, const char *qtcol,
                                 const char *qpk,
                                 char *err, size_t err_cap) {
    char upd_event[100];
    snprintf(upd_event, sizeof upd_event, "AFTER UPDATE OF %s", qtcol);
    if (fsqlv_create_trigger(st, vid, "", "AFTER INSERT", qtbl, qpk,
                             err, err_cap) != 0 ||
        fsqlv_create_trigger(st, vid, "u", upd_event, qtbl, qpk,
                             err, err_cap) != 0) {
        return -1;
    }
    return 0;
}

/* Backfill: queue existing rows that don't have an embedding yet,
 * not the whole table; a vectorizer retrofitted onto a table that
 * already has some embeddings shouldn't redo them (ON CONFLICT ...
 * DO NOTHING against the partial unique index). Returns 0, or -1 with
 * a message in err. */
static int fsqlv_backfill(const FsqlState *st, sqlite3_int64 vid,
                          const FsqlvQuoted *q,
                          char *err, size_t err_cap) {
    char sql[FSQLV_SQL_MAX];
    int n = snprintf(sql, sizeof sql,
        "INSERT INTO fractal_vectorizer_queue (vectorizer_id, source_pk_value) "
        "SELECT %lld, CAST(%s AS TEXT) FROM %s "
        "WHERE %s IS NULL AND %s IS NOT NULL "
        "ON CONFLICT (vectorizer_id, source_pk_value) "
        "  WHERE status IN ('pending','processing') DO NOTHING",
        (long long)vid, q->pk, q->src, q->ecol, q->tcol);
    if (n <= 0 || (size_t)n >= sizeof sql) {
        fsqlv_set_err(err, err_cap,
            "fractalsql: internal error building backfill SQL");
        return -1;
    }
    return fsqlv_exec(st->db, sql, err, err_cap);
}

/* ------------------------------------------------------------------ */
/* Chunking: options chunk_size / chunk_overlap / chunk_mode / chunk_table */
/* ------------------------------------------------------------------ */
/* With chunk_size in the options, the text column is split with fractal_chunk_text into a chunk table
 *   <chunk_table> (id INTEGER PRIMARY KEY, parent_id, chunk_no INTEGER, chunk_text TEXT, <embedding_col> BLOB, UNIQUE (parent_id, chunk_no))
 * (chunk_table defaults to <source_table>_chunks) and the vectorizer embeds the CHUNKS: it is registered on the chunk table, text column
 * chunk_text. Rows already in the source are chunked at once. Three temp triggers on the source keep the chunks current, like the
 * vectorizer's own: an insert chunks the new row, an update of the text column rechunks it, a delete removes its chunks. The vectorizer's
 * id is returned, as for a plain vectorizer. */

static int fsqlv_opt_int(const char *opts, const char *key, int dflt) {
    const char *p = fsql_json_top_level_value(opts, key);
    if (!p) return dflt;
    char *end = NULL;
    long v = strtol(p, &end, 10);
    return end == p ? dflt : (int)v;
}

static int fsqlv_opt_str(const char *opts, const char *key, char *out, size_t cap) {
    out[0] = '\0';
    const char *p = fsql_json_top_level_value(opts, key);
    if (!p || *p != '"') return 0;
    p++;
    size_t n = 0;
    while (*p && *p != '"' && n + 1 < cap) out[n++] = *p++;
    out[n] = '\0';
    return 1;
}

/* Creates the chunk table and the triggers and chunks the rows already there. On success the chunk table is named in ctab. */
static int fsqlv_chunk_setup(const FsqlState *st, const char *src_q, const char *src_name, const char *tcol_q,
                             const char *pk_q, const char *ecol, const char *opts,
                             char *ctab, size_t ctab_cap, char *err, size_t err_cap) {
    int size = fsqlv_opt_int(opts, "chunk_size", 0);
    int overlap = fsqlv_opt_int(opts, "chunk_overlap", 0);
    char mode[16];
    if (!fsqlv_opt_str(opts, "chunk_mode", mode, sizeof mode)) snprintf(mode, sizeof mode, "paragraph");
    if (size < 1 || size > 100000 || overlap < 0 || overlap >= size ||
        (strcmp(mode, "fixed") && strcmp(mode, "paragraph") && strcmp(mode, "sentence"))) {
        fsqlv_set_err(err, err_cap, "fractal_vectorizer_create: chunk_size must be 1..100000, chunk_overlap 0..chunk_size-1 and chunk_mode fixed, paragraph or sentence");
        return -1;
    }
    if (!fsqlv_opt_str(opts, "chunk_table", ctab, ctab_cap)) snprintf(ctab, ctab_cap, "%.60s_chunks", src_name);
    if (!fsqlv_ident_ok(ctab, 0) || !fsqlv_ident_ok(ecol, 0)) {
        fsqlv_set_err(err, err_cap, "fractalsql: invalid identifier");
        return -1;
    }
    char qctab[100], qecol[100];
    if (fsqlv_quote_ident(qctab, sizeof qctab, ctab, 0) != 0 || fsqlv_quote_ident(qecol, sizeof qecol, ecol, 0) != 0) {
        fsqlv_set_err(err, err_cap, "fractalsql: invalid identifier");
        return -1;
    }
    char sql[FSQLV_SQL_MAX * 2];
    snprintf(sql, sizeof sql,
        "CREATE TABLE IF NOT EXISTS %s (id INTEGER PRIMARY KEY, parent_id, chunk_no INTEGER NOT NULL, chunk_text TEXT NOT NULL, %s BLOB, "
        "UNIQUE (parent_id, chunk_no))", qctab, qecol);
    if (fsqlv_exec(st->db, sql, err, err_cap) != 0) return -1;
    /* the chunks of rows that are already there */
    snprintf(sql, sizeof sql,
        "INSERT OR IGNORE INTO %s (parent_id, chunk_no, chunk_text) "
        "SELECT s.%s, json_extract(j.value,'$.no'), json_extract(j.value,'$.text') "
        "FROM %s s, json_each(fractal_chunk_text(s.%s, %d, %d, '%s')) j WHERE s.%s IS NOT NULL",
        qctab, pk_q, src_q, tcol_q, size, overlap, mode, tcol_q);
    if (fsqlv_exec(st->db, sql, err, err_cap) != 0) return -1;
    /* the triggers keep them current */
    const char *tr = ctab;
    snprintf(sql, sizeof sql,
        "CREATE TEMP TRIGGER IF NOT EXISTS \"fractal_chunk_%s_i\" AFTER INSERT ON %s WHEN NEW.%s IS NOT NULL BEGIN "
        "INSERT OR IGNORE INTO %s (parent_id, chunk_no, chunk_text) SELECT NEW.%s, json_extract(j.value,'$.no'), json_extract(j.value,'$.text') "
        "FROM json_each(fractal_chunk_text(NEW.%s, %d, %d, '%s')) j; END",
        tr, src_q, tcol_q, qctab, pk_q, tcol_q, size, overlap, mode);
    if (fsqlv_exec(st->db, sql, err, err_cap) != 0) return -1;
    snprintf(sql, sizeof sql,
        "CREATE TEMP TRIGGER IF NOT EXISTS \"fractal_chunk_%s_u\" AFTER UPDATE OF %s ON %s BEGIN "
        "DELETE FROM %s WHERE parent_id = OLD.%s; "
        "INSERT OR IGNORE INTO %s (parent_id, chunk_no, chunk_text) SELECT NEW.%s, json_extract(j.value,'$.no'), json_extract(j.value,'$.text') "
        "FROM json_each(fractal_chunk_text(NEW.%s, %d, %d, '%s')) j WHERE NEW.%s IS NOT NULL; END",
        tr, tcol_q, src_q, qctab, pk_q, qctab, pk_q, tcol_q, size, overlap, mode, tcol_q);
    if (fsqlv_exec(st->db, sql, err, err_cap) != 0) return -1;
    snprintf(sql, sizeof sql,
        "CREATE TEMP TRIGGER IF NOT EXISTS \"fractal_chunk_%s_d\" AFTER DELETE ON %s BEGIN DELETE FROM %s WHERE parent_id = OLD.%s; END",
        tr, src_q, qctab, pk_q);
    return fsqlv_exec(st->db, sql, err, err_cap);
}

/* Drops the chunk triggers that belong to the chunk table ctab (no error when there are none). */
static void fsqlv_chunk_drop_triggers(const FsqlState *st, const char *ctab) {
    if (!fsqlv_ident_ok(ctab, 0)) return;
    char sql[300];
    static const char *const sfx[] = { "i", "u", "d" };
    for (int i = 0; i < 3; i++) {
        snprintf(sql, sizeof sql, "DROP TRIGGER IF EXISTS \"fractal_chunk_%s_%s\"", ctab, sfx[i]);
        sqlite3_exec(st->db, sql, NULL, NULL, NULL);
    }
}

/* fractal_vectorizer_create(source_table, text_col, embedding_col
 *                           [, options_json]) -> vectorizer id.
 * The options default is an optional TEXT argument defaulting to
 * '{}'. */
static void fsqlv_create_fn(sqlite3_context *ctx, int argc,
                            sqlite3_value **argv) {
    const FsqlState *st = (FsqlState *)sqlite3_user_data(ctx);
    FSQL_REFUSE_IN_GENERATED_SQL(ctx, st, "fractal_vectorizer_create");
    char err[FSQLV_ERR_MAX];
    err[0] = '\0';

    FsqlvCols c;
    c.src  = fsqlv_arg(argc, argv, 0, NULL);
    c.tcol = fsqlv_arg(argc, argv, 1, NULL);
    c.ecol = fsqlv_arg(argc, argv, 2, NULL);
    const char *opts = fsqlv_arg(argc, argv, 3, "{}");

    if (!c.src || !c.tcol || !c.ecol) {
        sqlite3_result_error(ctx,
            "fractal_vectorizer_create: source_table, text_col and "
            "embedding_col must not be NULL", -1);
        return;
    }

    /* Validate + quote BEFORE any string-built SQL sees the text. */
    FsqlvQuoted q;
    if (fsqlv_quote_cols(&c, &q) != 0) {
        sqlite3_result_error(ctx, "fractalsql: invalid identifier", -1);
        return;
    }

    if (fsqlv_ensure_schema(st, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }

    /* Single-column PK introspection. */
    char pk_col[80];
    if (fsqlv_find_pk(st, c.src, pk_col, sizeof pk_col, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }
    if (fsqlv_quote_ident(q.pk, sizeof q.pk, pk_col, 0) != 0) {
        sqlite3_result_error(ctx, "fractalsql: invalid identifier", -1);
        return;
    }

    /* Chunking: the vectorizer is then registered on the chunk table (see fsqlv_chunk_setup). */
    char chunk_tab[100];
    chunk_tab[0] = '\0';
    if (fsqlv_opt_int(opts, "chunk_size", 0) != 0 || fsql_json_top_level_value(opts, "chunk_size")) {
        if (fsqlv_check_columns(st, c.src, c.tcol, pk_col, err, sizeof err) != 0) {   /* the text column must be there (the pk column stands in for the embedding column, which lives in the chunk table) */
            sqlite3_result_error(ctx, err, -1);
            return;
        }
        if (fsqlv_chunk_setup(st, q.src, c.src, q.tcol, q.pk, c.ecol, opts, chunk_tab, sizeof chunk_tab, err, sizeof err) != 0) {
            sqlite3_result_error(ctx, err, -1);
            return;
        }
        c.src = chunk_tab;
        c.tcol = "chunk_text";
        snprintf(pk_col, sizeof pk_col, "id");
        if (fsqlv_quote_cols(&c, &q) != 0 || fsqlv_quote_ident(q.pk, sizeof q.pk, pk_col, 0) != 0) {
            sqlite3_result_error(ctx, "fractalsql: invalid identifier", -1);
            return;
        }
    }

    /* The text and embedding columns must exist in the source table:
     * a vectorizer over a column that is not there can never process a
     * row, so it is refused here rather than at queue time. */
    if (fsqlv_check_columns(st, c.src, c.tcol, c.ecol,
                            err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }

    /* Duplicate-vectorizer check up front, naming the existing id in
     * the error. */
    sqlite3_int64 existing = 0;
    if (fsqlv_find_dup(st, &c, &existing) == 1) {
        char msg[FSQLV_ERR_MAX];
        snprintf(msg, sizeof msg,
                 "fractal_vectorizer_create: a vectorizer for %.64s.%.64s "
                 "-> %.64s already exists (id=%lld)",
                 q.src, q.tcol, q.ecol, (long long)existing);
        sqlite3_result_error(ctx, msg, -1);
        return;
    }

    /* Registry row. */
    sqlite3_int64 vid = 0;
    if (fsqlv_insert_registry(st, &c, pk_col, opts, &vid,
                              err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }

    if (fsqlv_create_triggers(st, vid, q.src, q.tcol, q.pk,
                              err, sizeof err) != 0) {
        fsqlv_create_cleanup(st, vid);
        sqlite3_result_error(ctx, err, -1);
        return;
    }

    if (fsqlv_backfill(st, vid, &q, err, sizeof err) != 0) {
        fsqlv_create_cleanup(st, vid);
        sqlite3_result_error(ctx, err, -1);
        return;
    }

    sqlite3_result_int64(ctx, vid);
}

/* ------------------------------------------------------------------ */
/* pause / resume / drop                                               */
/* ------------------------------------------------------------------ */

/* fractal_vectorizer_pause(id) / fractal_vectorizer_resume(id):
 * shared body. `enabled` is the new registry value; fn_name appears in
 * the "no vectorizer with id" error. Idempotent (pausing an
 * already-paused id is a no-op); the only real failure
 * mode is an id that doesn't exist. */
static void fsqlv_pause_resume_impl(sqlite3_context *ctx,
                                    sqlite3_value *id_arg,
                                    int enabled, const char *fn_name) {
    const FsqlState *st = (FsqlState *)sqlite3_user_data(ctx);

    if (sqlite3_value_type(id_arg) == SQLITE_NULL) {
        sqlite3_result_error(ctx,
            "fractal_vectorizer_pause: no vectorizer with id NULL", -1);
        return;
    }
    sqlite3_int64 vid = sqlite3_value_int64(id_arg);

    char err[FSQLV_ERR_MAX];
    err[0] = '\0';
    if (fsqlv_ensure_schema(st, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(st->db,
            "UPDATE fractal_vectorizers SET enabled=?1 WHERE id=?2",
            -1, &stmt, NULL) != SQLITE_OK) {
        sqlite3_result_error(ctx, sqlite3_errmsg(st->db), -1);
        return;
    }
    sqlite3_bind_int(stmt, 1, enabled);
    sqlite3_bind_int64(stmt, 2, vid);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE) {
        sqlite3_result_error(ctx, sqlite3_errmsg(st->db), -1);
        return;
    }
    if (sqlite3_changes(st->db) == 0) {
        char msg[128];
        snprintf(msg, sizeof msg,
                 "%s: no vectorizer with id %lld", fn_name, (long long)vid);
        sqlite3_result_error(ctx, msg, -1);
        return;
    }
    sqlite3_result_int(ctx, 0);
}

static void fsqlv_pause_fn(sqlite3_context *ctx, int argc,
                           sqlite3_value **argv) {
    (void)argc;
    FSQL_REFUSE_IN_GENERATED_SQL(ctx, (const FsqlState *)sqlite3_user_data(ctx),
                                 "fractal_vectorizer_pause");
    fsqlv_pause_resume_impl(ctx, argv[0], 0, "fractal_vectorizer_pause");
}

static void fsqlv_resume_fn(sqlite3_context *ctx, int argc,
                            sqlite3_value **argv) {
    (void)argc;
    FSQL_REFUSE_IN_GENERATED_SQL(ctx, (const FsqlState *)sqlite3_user_data(ctx),
                                 "fractal_vectorizer_resume");
    fsqlv_pause_resume_impl(ctx, argv[0], 1, "fractal_vectorizer_resume");
}

/* fractal_vectorizer_drop(id) is irreversible: drop the enqueue trigger
 * (if still installed), delete the queue rows and the rate-window
 * counter, delete the registry row (ON DELETE CASCADE, applied by
 * hand). For a temporary stop that keeps config/history, use
 * fractal_vectorizer_pause() instead. */
static void fsqlv_drop_fn(sqlite3_context *ctx, int argc,
                          sqlite3_value **argv) {
    (void)argc;
    const FsqlState *st = (FsqlState *)sqlite3_user_data(ctx);
    FSQL_REFUSE_IN_GENERATED_SQL(ctx, st, "fractal_vectorizer_drop");

    if (sqlite3_value_type(argv[0]) == SQLITE_NULL) {
        sqlite3_result_error(ctx,
            "fractal_vectorizer_drop: no vectorizer with id NULL", -1);
        return;
    }
    sqlite3_int64 vid = sqlite3_value_int64(argv[0]);

    char err[FSQLV_ERR_MAX];
    err[0] = '\0';
    if (fsqlv_ensure_schema(st, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(st->db,
            "SELECT id FROM fractal_vectorizers WHERE id=?1",
            -1, &stmt, NULL) != SQLITE_OK) {
        sqlite3_result_error(ctx, sqlite3_errmsg(st->db), -1);
        return;
    }
    sqlite3_bind_int64(stmt, 1, vid);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    if (rc != SQLITE_ROW) {
        char msg[128];
        snprintf(msg, sizeof msg,
                 "fractal_vectorizer_drop: no vectorizer with id %lld",
                 (long long)vid);
        sqlite3_result_error(ctx, msg, -1);
        return;
    }

    /* A vectorizer on a chunk table: the triggers that keep the chunks current (on the source table) go too. The chunk table and its rows stay. */
    {
        sqlite3_stmt *ct = NULL;
        if (sqlite3_prepare_v2(st->db, "SELECT source_table FROM fractal_vectorizers WHERE id=?1", -1, &ct, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(ct, 1, vid);
            if (sqlite3_step(ct) == SQLITE_ROW) fsqlv_chunk_drop_triggers(st, (const char *)sqlite3_column_text(ct, 0));
        }
        sqlite3_finalize(ct);
    }

    /* The triggers may already be gone (source table dropped since
     * create; SQLite took the temp triggers with it), IF EXISTS keeps
     * this a clean no-op. */
    char sql[FSQLV_SQL_MAX];
    if (fsqlv_drop_triggers(st, vid, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }
    snprintf(sql, sizeof sql,
             "DELETE FROM fractal_vectorizer_queue WHERE vectorizer_id=%lld;",
             (long long)vid);
    if (fsqlv_exec(st->db, sql, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }
    snprintf(sql, sizeof sql,
             "DELETE FROM fractal_vectorizer_rate_window WHERE "
             "vectorizer_id=%lld;", (long long)vid);
    if (fsqlv_exec(st->db, sql, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }
    snprintf(sql, sizeof sql,
             "DELETE FROM fractal_vectorizers WHERE id=%lld;",
             (long long)vid);
    if (fsqlv_exec(st->db, sql, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }
    sqlite3_result_int(ctx, 0);
}

/* ------------------------------------------------------------------ */
/* fractal_vectorizer_process_queue                                    */
/* ------------------------------------------------------------------ */

/* Read a vectorizer's options JSON for the rate cap. Uses json_extract
 * when the host SQLite ships JSON1; without it the cap is invisible
 * and every row is processed uncapped (the pre-cap behavior).
 * Returns 0 and fills *max_calls (-1 = no cap) / *window_secs. */
static void fsqlv_read_rate_cap(const FsqlState *st, const char *options,
                                int *max_calls, int *window_secs) {
    *max_calls = -1;
    *window_secs = 3600;

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(st->db,
            "SELECT json_extract(?1,'$.max_embeds_per_window'), "
            "       json_extract(?1,'$.rate_window_secs')",
            -1, &stmt, NULL) != SQLITE_OK)
        return;                              /* no JSON1: no cap */

    sqlite3_bind_text(stmt, 1, options, -1, SQLITE_TRANSIENT);
    if (sqlite3_step(stmt) == SQLITE_ROW &&
        sqlite3_column_type(stmt, 0) == SQLITE_INTEGER) {
        *max_calls = sqlite3_column_int(stmt, 0);
        if (sqlite3_column_type(stmt, 1) == SQLITE_INTEGER)
            *window_secs = sqlite3_column_int(stmt, 1);
        if (*window_secs < 1) *window_secs = 1;   /* clamp a bad override */
        if (*max_calls < 0) *max_calls = 0;
    }
    sqlite3_finalize(stmt);
}

/* Apply (or defer under) a vectorizer's rolling-window rate cap.
 * vid is the registry id (the window counter's key); qid is the queue
 * row id (what gets put back on a cap hit). Returns 0 = row may
 * proceed (window call consumed), 1 = cap hit; the row goes back to
 * 'pending' and is NOT counted as processed, -1 = window bookkeeping
 * broke (the row is failed, the batch continues). */
static int fsqlv_rate_gate(const FsqlState *st, sqlite3_int64 vid,
                           sqlite3_int64 qid, int max_calls,
                           int window_secs, char *err, size_t err_cap) {
    char sql[256];
    snprintf(sql, sizeof sql,
             "INSERT INTO fractal_vectorizer_rate_window (vectorizer_id) "
             "VALUES (%lld) ON CONFLICT (vectorizer_id) DO NOTHING",
             (long long)vid);
    if (fsqlv_exec(st->db, sql, err, err_cap) != 0) return -1;

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(st->db,
            "SELECT window_start, window_calls "
            "FROM fractal_vectorizer_rate_window WHERE vectorizer_id=?1",
            -1, &stmt, NULL) != SQLITE_OK) {
        fsqlv_set_err(err, err_cap, "fractal_vectorizer_process_queue: %s",
                      sqlite3_errmsg(st->db));
        return -1;
    }
    sqlite3_bind_int64(stmt, 1, vid);
    int rc = sqlite3_step(stmt);
    if (rc != SQLITE_ROW) {
        fsqlv_set_err(err, err_cap, "fractal_vectorizer_process_queue: %s",
                      sqlite3_errmsg(st->db));
        sqlite3_finalize(stmt);
        return -1;
    }
    sqlite3_int64 wstart = sqlite3_column_int64(stmt, 0);
    sqlite3_int64 wcalls = sqlite3_column_int64(stmt, 1);
    sqlite3_finalize(stmt);

    sqlite3_int64 now = 0;
    sqlite3_stmt *nowq = NULL;
    if (sqlite3_prepare_v2(st->db,
            "SELECT CAST(strftime('%s','now') AS INTEGER)",
            -1, &nowq, NULL) == SQLITE_OK) {
        if (sqlite3_step(nowq) == SQLITE_ROW)
            now = sqlite3_column_int64(nowq, 0);
        sqlite3_finalize(nowq);
    }

    if (now - wstart > (sqlite3_int64)window_secs) {
        wstart = now;
        wcalls = 0;
    }
    if (wcalls >= (sqlite3_int64)max_calls) {
        /* Cap hit for this vectorizer's current window: put the row
         * back to 'pending' (the claim transaction already moved it to
         * 'processing') and move on to the next queue row. Not counted
         * in n_processed; it wasn't processed, just deferred. */
        if (sqlite3_prepare_v2(st->db,
                "UPDATE fractal_vectorizer_queue "
                "SET status='pending', processing_started_at=NULL "
                "WHERE id=?1", -1, &stmt, NULL) != SQLITE_OK) {
            fsqlv_set_err(err, err_cap, "fractal_vectorizer_process_queue: %s",
                          sqlite3_errmsg(st->db));
            return -1;
        }
        sqlite3_bind_int64(stmt, 1, qid);
        sqlite3_step(stmt);
        sqlite3_finalize(stmt);
        return 1;
    }

    snprintf(sql, sizeof sql,
             "UPDATE fractal_vectorizer_rate_window "
             "SET window_start=%lld, window_calls=%lld "
             "WHERE vectorizer_id=%lld",
             (long long)wstart, (long long)(wcalls + 1), (long long)vid);
    if (fsqlv_exec(st->db, sql, err, err_cap) != 0) return -1;
    return 0;
}

/* ------------------------------------------------------------------ */
/* fractal_vectorizer_process_queue                                    */
/* ------------------------------------------------------------------ */

/* Marks one queue row failed with `msg` (the row goes into 'failed'
 * status; it counts as processed). */
static void fsqlv_fail_row(sqlite3_stmt *fail_u, sqlite3_int64 qid,
                           const char *msg) {
    sqlite3_reset(fail_u);
    sqlite3_bind_text(fail_u, 1, msg, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(fail_u, 2, qid);
    sqlite3_step(fail_u);
}

/* Marks one queue row done (no error text; it counts as processed). */
static void fsqlv_done_row(sqlite3_stmt *done_u, sqlite3_int64 qid) {
    sqlite3_reset(done_u);
    sqlite3_clear_bindings(done_u);
    sqlite3_bind_int64(done_u, 1, qid);
    sqlite3_step(done_u);
}

/* An optional SQL argument as INT (`dflt` when the argument is absent
 * or SQL NULL; the text twin lives in the create section). */
static int fsqlv_arg_int(int argc, sqlite3_value **argv, int i, int dflt) {
    return (argc > i && sqlite3_value_type(argv[i]) != SQLITE_NULL)
         ? fsql_value_int(argv[i]) : dflt;
}

/* Stale reclaim: rows stranded in 'processing' by a caller that
 * crashed or was killed mid-batch: claiming a row only protects
 * against concurrent callers racing each other, not against a
 * caller that claimed a row and never came back. Epoch
 * text/integer coercion is pinned with explicit CASTs so the
 * comparison is numeric on both sides. Returns 0, or -1 with the
 * engine's message in err. */
static int fsqlv_reclaim_stale(FsqlState *st, int stale_secs,
                               char *err, size_t err_cap) {
    sqlite3_stmt *u = NULL;
    if (sqlite3_prepare_v2(st->db,
            "UPDATE fractal_vectorizer_queue "
            "SET status='pending', processing_started_at=NULL "
            "WHERE status='processing' "
            "  AND processing_started_at IS NOT NULL "
            "  AND CAST(processing_started_at AS INTEGER) < "
            "      CAST(strftime('%s','now') AS INTEGER) - ?1",
            -1, &u, NULL) != SQLITE_OK) {
        fsqlv_set_err(err, err_cap, "%s", sqlite3_errmsg(st->db));
        return -1;
    }
    sqlite3_bind_int(u, 1, stale_secs);
    int rc = sqlite3_step(u);
    sqlite3_finalize(u);
    if (rc != SQLITE_DONE) {
        fsqlv_set_err(err, err_cap, "%s", sqlite3_errmsg(st->db));
        return -1;
    }
    /* Retention: finished work is not kept forever. 'done' rows older than an hour and 'failed' rows older
     * than a day are dropped on every pass, so the (temp) queue cannot grow without bound. Best effort. */
    sqlite3_exec(st->db,
        "DELETE FROM fractal_vectorizer_queue "
        "WHERE (status='done'   AND updated_at < CAST(strftime('%s','now') AS INTEGER) - 3600) "
        "   OR (status='failed' AND updated_at < CAST(strftime('%s','now') AS INTEGER) - 86400)",
        NULL, NULL, NULL);
    return 0;
}

/* Appends the comma-joined "id1,id2,...,idN" id list for the claimed
 * batch into sql[0..sql_cap), starting at offset `used` (the UPDATE
 * prefix already written there). Returns the new `used` length on
 * success, 0 if any id's rendered text would overflow the scratch
 * buffer (the caller treats 0 as "bail out, building the claim SQL
 * failed"). */
static size_t fsqlv_append_claim_ids(char *sql, size_t sql_cap, size_t used,
                                     const sqlite3_int64 *ids, int n_claim) {
    for (int i = 0; i < n_claim; i++) {
        int n = snprintf(sql + used, sql_cap - used, "%s%lld",
                         i ? "," : "", (long long)ids[i]);
        if (n <= 0 || (size_t)n >= sql_cap - used) return 0;  /* truncation */
        used += (size_t)n;
    }
    return used;
}

/* Builds and executes the claim UPDATE's "id IN (...)" SQL for the
 * selected ids (plain int64 text, nothing injectable) within the
 * already-open claim transaction. Returns 0 on success, -1 with err
 * set (the transaction is left for the caller to COMMIT/ROLLBACK). */
static int fsqlv_run_claim_update(FsqlState *st, const sqlite3_int64 *ids,
                                  int n_claim, char *err, size_t err_cap) {
    char sql[FSQLV_SQL_MAX];
    int n = snprintf(sql, sizeof sql,
        "UPDATE fractal_vectorizer_queue "
        "SET status='processing', "
        "    processing_started_at="
        "      CAST(strftime('%%s','now') AS INTEGER), "
        "    updated_at=CAST(strftime('%%s','now') AS INTEGER) "
        "WHERE status='pending' AND id IN (");
    size_t used = (n > 0 && (size_t)n < sizeof sql)
                ? fsqlv_append_claim_ids(sql, sizeof sql, (size_t)n,
                                         ids, n_claim)
                : 0;
    if (used == 0 || used + 2 >= sizeof sql) {
        fsqlv_set_err(err, err_cap,
                      "fractal_vectorizer_process_queue: internal error "
                      "building claim SQL");
        return -1;
    }
    memcpy(sql + used, ")", 2);
    return fsqlv_exec(st->db, sql, err, err_cap);
}

/* Claims n_claim queue rows: BEGIN IMMEDIATE + conditional UPDATE +
 * COMMIT, the FOR UPDATE SKIP LOCKED analog. busy_timeout is
 * per-connection, so the 5 s claim window is set here and restored
 * (to SQLite's stock no-handler default) once the claim transaction
 * closes; a host-installed busy handler cannot be read back and
 * reinstalled, which is the one observable cost of the restore. TEMP
 * tables are connection-private, so contention here is theoretical;
 * the transaction shape is kept anyway for defense in depth. Returns
 * 0, or -1 with err set (the transaction was rolled back).
 *
 * The claim UPDATE renders each id as <= 20 characters plus a comma
 * into a fixed FSQLV_SQL_MAX scratch (prefix below is well under
 * 256 bytes). Keep the claimed batch within what renders without
 * truncation; a larger batch would otherwise abort the whole run
 * with "internal error building claim SQL" after a wasted
 * BEGIN/ROLLBACK round-trip. */
static int fsqlv_claim_rows(FsqlState *st, const sqlite3_int64 *ids,
                            int n_claim, char *err, size_t err_cap) {
    sqlite3_busy_timeout(st->db, FSQLV_CLAIM_BUSY_MS);
    int failed = 0;
    if (fsqlv_exec(st->db, "BEGIN IMMEDIATE", err, err_cap) != 0) {
        failed = 1;
    } else {
        if (fsqlv_run_claim_update(st, ids, n_claim, err, err_cap) != 0)
            failed = 1;
        if (failed) {
            sqlite3_exec(st->db, "ROLLBACK", NULL, NULL, NULL);
        } else if (fsqlv_exec(st->db, "COMMIT", err, err_cap) != 0) {
            sqlite3_exec(st->db, "ROLLBACK", NULL, NULL, NULL);
            failed = 1;
        }
    }
    sqlite3_busy_timeout(st->db, 0);       /* restore the stock default */
    return failed ? -1 : 0;
}

/* Reads the source row's text. The PK column is cast to text for the
 * comparison (never the reverse) so this works generically across
 * int/real/text PKs without a type lookup (a correctness-over-index-
 * use trade). On the 1 = found path, *txt_q_p stays open -- `*text`
 * points into that statement's memory until the embed+write step
 * (fsqlv_embed_and_write) finalizes it. Returns 1 = found (*text
 * set), 0 = the source row is gone or its text column went NULL since
 * this queue entry was created (nothing to embed, not a failure; the
 * statement is finalized), -1 = engine error (rowerr set; the
 * statement is finalized). */
static int fsqlv_read_source_text(FsqlState *st, const char *sql,
                                  const char *qtbl, const char *pk_val,
                                  sqlite3_stmt **txt_q_p,
                                  const char **text, char *rowerr) {
    *txt_q_p = NULL;
    *text = NULL;
    if (sqlite3_prepare_v2(st->db, sql, -1, txt_q_p, NULL) != SQLITE_OK) {
        snprintf(rowerr, FSQLV_ERR_MAX,
                 "fractal_vectorizer_process_queue: source read failed "
                 "for %.64s: %.160s", qtbl, sqlite3_errmsg(st->db));
        return -1;
    }
    sqlite3_bind_text(*txt_q_p, 1, pk_val, -1, SQLITE_TRANSIENT);
    int src_rc = sqlite3_step(*txt_q_p);
    if (src_rc != SQLITE_ROW && src_rc != SQLITE_DONE) {
        snprintf(rowerr, FSQLV_ERR_MAX,
                 "fractal_vectorizer_process_queue: source read failed "
                 "for %.64s: %.160s", qtbl, sqlite3_errmsg(st->db));
        sqlite3_finalize(*txt_q_p);
        *txt_q_p = NULL;
        return -1;
    }
    const char *t = (src_rc == SQLITE_ROW)
                  ? (const char *)sqlite3_column_text(*txt_q_p, 0) : NULL;
    if (src_rc == SQLITE_DONE || !t) {
        sqlite3_finalize(*txt_q_p);
        *txt_q_p = NULL;
        return 0;
    }
    *text = t;
    return 1;
}

/* Embeds `text` and writes the canonical fractal_vector BLOB back to
 * the source row. `text` points into *txt_q_p's memory; the statement
 * is finalized (and the handle NULLed) on every path out of here.
 * Returns 0 on success, -1 with rowerr set on any failure. */
static int fsqlv_embed_and_write(FsqlState *st, const FsqlvQuoted *q,
                                 const char *pk_val, const char *text,
                                 sqlite3_stmt **txt_q_p,
                                 char *rowerr) {
    /* Same 4 MiB input bound as fractal_embed above: the reasoning
     * layer caps the response, not the query. */
    unsigned char *blob = NULL;
    int nbytes = 0;
    int erc;
    if (strlen(text) > FSQL_MAX_INPUT_BYTES) {
        snprintf(rowerr, FSQLV_ERR_MAX,
                 "fractal_vectorizer_process_queue: source text exceeds "
                 "the 4 MiB embed limit");
        erc = -1;
    } else {
        erc = fsqlv_embed(st, text, &blob, &nbytes, rowerr, FSQLV_ERR_MAX);
    }
    if (erc != 0) {
        sqlite3_finalize(*txt_q_p);
        *txt_q_p = NULL;
        return -1;
    }

    char sql[FSQLV_SQL_MAX];
    snprintf(sql, sizeof sql,
             "UPDATE %s SET %s = ?1 WHERE CAST(%s AS TEXT) = ?2",
             q->src, q->ecol, q->pk);
    sqlite3_stmt *wr_u = NULL;
    if (sqlite3_prepare_v2(st->db, sql, -1, &wr_u, NULL) != SQLITE_OK) {
        snprintf(rowerr, FSQLV_ERR_MAX,
                 "fractal_vectorizer_process_queue: embed write failed "
                 "for %.64s: %.160s", q->src, sqlite3_errmsg(st->db));
        sqlite3_free(blob);
        sqlite3_finalize(*txt_q_p);
        *txt_q_p = NULL;
        return -1;
    }
    sqlite3_bind_blob(wr_u, 1, blob, nbytes, SQLITE_TRANSIENT);
    sqlite3_bind_text(wr_u, 2, pk_val, -1, SQLITE_TRANSIENT);
    int wrc = sqlite3_step(wr_u);
    sqlite3_free(blob);
    sqlite3_finalize(wr_u);
    sqlite3_finalize(*txt_q_p);
    *txt_q_p = NULL;
    if (wrc != SQLITE_DONE) {
        snprintf(rowerr, FSQLV_ERR_MAX,
                 "fractal_vectorizer_process_queue: embed write failed "
                 "for %.64s: %.160s", q->src, sqlite3_errmsg(st->db));
        return -1;
    }
    return 0;
}

/* Process one claimed queue row: re-read it, re-validate the
 * registry's identifiers (the registry values were validated at
 * create() time; the re-validation before EVERY interpolation is
 * defense in depth -- they live in a mutable temp table), apply the
 * rate cap, read the source row's text, embed it and write the
 * canonical BLOB back; then mark the queue row done or failed.
 * Returns 1 when the row counts as processed (done or failed), 0 when
 * it does not (it vanished from the queue, or the rate cap deferred
 * it: it goes back to 'pending' and is NOT counted). `rowerr` is
 * FSQLV_ERR_MAX bytes. */
static int fsqlv_process_one_row(FsqlState *st, sqlite3_stmt *row_q,
                                 sqlite3_stmt *done_u, sqlite3_stmt *fail_u,
                                 sqlite3_int64 qid, char *rowerr) {
    sqlite3_reset(row_q);
    sqlite3_clear_bindings(row_q);
    sqlite3_bind_int64(row_q, 1, qid);
    if (sqlite3_step(row_q) != SQLITE_ROW) return 0;

    const char *pk_val = (const char *)sqlite3_column_text(row_q, 0);
    const char *tbl    = (const char *)sqlite3_column_text(row_q, 1);
    const char *pkcol  = (const char *)sqlite3_column_text(row_q, 2);
    const char *tcol   = (const char *)sqlite3_column_text(row_q, 3);
    const char *ecol   = (const char *)sqlite3_column_text(row_q, 4);
    const char *opts   = (const char *)sqlite3_column_text(row_q, 5);
    sqlite3_int64 reg_id = sqlite3_column_int64(row_q, 6);
    if (!pk_val) pk_val = "";
    if (!opts || !*opts) opts = "{}";

    FsqlvQuoted q;
    if (fsqlv_quote_ident(q.src, sizeof q.src, tbl, 1) != 0 ||
        fsqlv_quote_ident(q.pk, sizeof q.pk, pkcol, 0) != 0 ||
        fsqlv_quote_ident(q.tcol, sizeof q.tcol, tcol, 0) != 0 ||
        fsqlv_quote_ident(q.ecol, sizeof q.ecol, ecol, 0) != 0) {
        snprintf(rowerr, FSQLV_ERR_MAX,
                 "fractal_vectorizer_process_queue: invalid identifier "
                 "in registry for vectorizer %lld", (long long)reg_id);
        fsqlv_fail_row(fail_u, qid, rowerr);
        return 1;
    }

    /* Rate cap, read fresh per row so a cap edited mid-batch takes
     * effect on the very next row, and so a batch mixing rows from
     * several vectorizers applies each one's own cap correctly. */
    int max_calls = -1;
    int window_secs = 3600;
    fsqlv_read_rate_cap(st, opts, &max_calls, &window_secs);
    if (max_calls >= 0) {
        int grc = fsqlv_rate_gate(st, reg_id, qid, max_calls,
                                  window_secs, rowerr, FSQLV_ERR_MAX);
        if (grc < 0) {
            /* Window bookkeeping broke: fail this row, not the
             * whole batch. */
            fsqlv_fail_row(fail_u, qid, rowerr);
            return 1;
        }
        if (grc > 0) return 0;   /* deferred: stays pending, uncounted */
    }

    /* Read the source row's text. */
    char sql[FSQLV_SQL_MAX];
    snprintf(sql, sizeof sql,
             "SELECT %s FROM %s WHERE CAST(%s AS TEXT) = ?1",
             q.tcol, q.src, q.pk);
    sqlite3_stmt *txt_q = NULL;
    const char *text = NULL;
    int got = fsqlv_read_source_text(st, sql, q.src, pk_val,
                                     &txt_q, &text, rowerr);
    if (got < 0) {
        fsqlv_fail_row(fail_u, qid, rowerr);
        return 1;
    }
    if (got == 0) {
        /* Source row deleted, or its text column went NULL, since
         * this queue entry was created; nothing to embed, not a
         * failure. */
        fsqlv_done_row(done_u, qid);
        return 1;
    }

    /* Embed + write the canonical BLOB back to the source row. */
    if (fsqlv_embed_and_write(st, &q, pk_val, text, &txt_q, rowerr) != 0) {
        fsqlv_fail_row(fail_u, qid, rowerr);
        return 1;
    }
    fsqlv_done_row(done_u, qid);
    return 1;
}

/* Option "index_ensure": true on a vectorizer (off by default). After a batch that embedded rows for it, the index on the vectorizer's
 * embedding column (the chunk table's "embedding" when it chunks) is brought up to date with fractal_index_ensure: a few added rows are
 * folded in, a large change rebuilds. Only an index that already exists is touched (this never creates one), and a failure never fails
 * the batch. */
static void fsqlv_ensure_indexes(FsqlState *st, const sqlite3_int64 *ids, int n_claim) {
    char sql[FSQLV_SQL_MAX];
    int n = snprintf(sql, sizeof sql,
        "SELECT DISTINCT "
        "  CASE WHEN json_extract(v.options,'$.chunk_table') IS NOT NULL THEN json_extract(v.options,'$.chunk_table') ELSE v.source_table END, "
        "  CASE WHEN json_extract(v.options,'$.chunk_table') IS NOT NULL THEN 'embedding' ELSE v.embedding_col END "
        "FROM fractal_vectorizer_queue q JOIN fractal_vectorizers v ON v.id = q.vectorizer_id "
        "WHERE q.status='done' AND json_extract(v.options,'$.index_ensure') IN (1,'true') AND q.id IN (");
    size_t used = (n > 0 && (size_t)n < sizeof sql) ? fsqlv_append_claim_ids(sql, sizeof sql, (size_t)n, ids, n_claim) : 0;
    if (used == 0 || used + 2 >= sizeof sql) return;
    memcpy(sql + used, ")", 2);
    sqlite3_stmt *q = NULL;
    if (sqlite3_prepare_v2(st->db, sql, -1, &q, NULL) != SQLITE_OK) return;
    char *tbl[16]; char *col[16]; int nt = 0;
    while (nt < 16 && sqlite3_step(q) == SQLITE_ROW) {
        const char *a = (const char *)sqlite3_column_text(q, 0), *b = (const char *)sqlite3_column_text(q, 1);
        if (!a || !b) continue;
        tbl[nt] = sqlite3_mprintf("%s", a); col[nt] = sqlite3_mprintf("%s", b); nt++;
    }
    sqlite3_finalize(q);
    for (int i = 0; i < nt; i++) {
        sqlite3_stmt *e = NULL;
        if (sqlite3_prepare_v2(st->db,
                "SELECT CASE WHEN EXISTS (SELECT 1 FROM fractal_index_meta WHERE tbl=?1 AND col=?2) "
                "THEN fractal_index_ensure(?1,?2) END", -1, &e, NULL) == SQLITE_OK) {
            sqlite3_bind_text(e, 1, tbl[i], -1, SQLITE_STATIC);
            sqlite3_bind_text(e, 2, col[i], -1, SQLITE_STATIC);
            sqlite3_step(e);
        }
        if (e) sqlite3_finalize(e);
        sqlite3_free(tbl[i]); sqlite3_free(col[i]);
    }
}

/* fractal_vectorizer_process_queue([batch_size [, stale_after_secs]])
 * -> number of rows actually processed (done + failed); a row
 * deferred by the rate cap or belonging to a paused vectorizer isn't
 * counted. */
static void fsqlv_process_fn(sqlite3_context *ctx, int argc,
                             sqlite3_value **argv) {
    FsqlState *st = (FsqlState *)sqlite3_user_data(ctx);
    FSQL_REFUSE_IN_GENERATED_SQL(ctx, st, "fractal_vectorizer_process_queue");
    char err[FSQLV_ERR_MAX];
    err[0] = '\0';

    int batch = fsqlv_arg_int(argc, argv, 0, FSQLV_DEFAULT_BATCH);
    int stale_secs = fsqlv_arg_int(argc, argv, 1, FSQLV_DEFAULT_STALE_SECS);

    if (batch < 1 || batch > FSQLV_MAX_BATCH) {
        char msg[128];
        snprintf(msg, sizeof msg,
                 "fractal_vectorizer_process_queue: batch_size must be "
                 "1..%d, got %d", FSQLV_MAX_BATCH, batch);
        sqlite3_result_error(ctx, msg, -1);
        return;
    }
    if (stale_secs < 1) {
        sqlite3_result_error(ctx,
            "fractal_vectorizer_process_queue: stale_after must be a "
            "positive number of seconds", -1);
        return;
    }

    if (fsqlv_ensure_schema(st, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }
    if (fsqlv_reclaim_stale(st, stale_secs, err, sizeof err) != 0) {
        sqlite3_result_error(ctx, err, -1);
        return;
    }

    /* Candidate selection: oldest created_at first, enabled
     * vectorizers only, capped at batch_size. */
    sqlite3_int64 *ids = (sqlite3_int64 *)malloc(
        (size_t)batch * sizeof(sqlite3_int64));
    if (!ids) {
        sqlite3_result_error_nomem(ctx);
        return;
    }

    sqlite3_stmt *q = NULL;
    if (sqlite3_prepare_v2(st->db,
            "SELECT q.id "
            "FROM fractal_vectorizer_queue q "
            "JOIN fractal_vectorizers v ON v.id = q.vectorizer_id "
            "WHERE q.status='pending' AND v.enabled=1 "
            "ORDER BY q.created_at LIMIT ?1",
            -1, &q, NULL) != SQLITE_OK) {
        sqlite3_result_error(ctx, sqlite3_errmsg(st->db), -1);
        free(ids);
        return;
    }
    sqlite3_bind_int(q, 1, batch);
    int n_claim = 0;
    while (sqlite3_step(q) == SQLITE_ROW && n_claim < batch) {
        ids[n_claim] = sqlite3_column_int64(q, 0);
        n_claim++;
    }
    sqlite3_finalize(q);
    if (n_claim == 0) {
        free(ids);
        sqlite3_result_int(ctx, 0);
        return;
    }

    /* The loop above caps n_claim at batch, so this only ever reduces
     * it (see fsqlv_claim_rows for why); remaining rows are picked up
     * by the next process_queue call. */
    {
        int max_claim = (FSQLV_SQL_MAX - 256 - 2) / 21;
        if (n_claim > max_claim) n_claim = max_claim;
    }

    if (fsqlv_claim_rows(st, ids, n_claim, err, sizeof err) != 0) {
        free(ids);
        sqlite3_result_error(ctx, err, -1);
        return;
    }

    /* Per-row statements, prepared once and reset per row. */
    sqlite3_stmt *row_q = NULL;    /* re-read one claimed queue row     */
    sqlite3_stmt *done_u = NULL;   /* mark done                         */
    sqlite3_stmt *fail_u = NULL;   /* mark failed + error text          */
    int ok = sqlite3_prepare_v2(st->db,
        "SELECT q.source_pk_value, v.source_table, v.source_pk_col, "
        "       v.text_col, v.embedding_col, v.options, v.id "
        "FROM fractal_vectorizer_queue q "
        "JOIN fractal_vectorizers v ON v.id = q.vectorizer_id "
        "WHERE q.id=?1 AND q.status='processing'",
        -1, &row_q, NULL) == SQLITE_OK
        && sqlite3_prepare_v2(st->db,
        "UPDATE fractal_vectorizer_queue "
        "SET status='done', error=NULL, "
        "    updated_at=CAST(strftime('%s','now') AS INTEGER) "
        "WHERE id=?1", -1, &done_u, NULL) == SQLITE_OK
        && sqlite3_prepare_v2(st->db,
        "UPDATE fractal_vectorizer_queue SET status='failed', "
        "    error=?1, "
        "    updated_at=CAST(strftime('%s','now') AS INTEGER) "
        "WHERE id=?2", -1, &fail_u, NULL) == SQLITE_OK;
    if (!ok) {
        if (row_q) sqlite3_finalize(row_q);
        if (done_u) sqlite3_finalize(done_u);
        if (fail_u) sqlite3_finalize(fail_u);
        free(ids);
        sqlite3_result_error(ctx, sqlite3_errmsg(st->db), -1);
        return;
    }

    int n_processed = 0;
    char rowerr[FSQLV_ERR_MAX];

    for (int i = 0; i < n_claim; i++) {
        n_processed += fsqlv_process_one_row(st, row_q, done_u, fail_u,
                                             ids[i], rowerr);
    }

    if (row_q) sqlite3_finalize(row_q);
    if (done_u) sqlite3_finalize(done_u);
    if (fail_u) sqlite3_finalize(fail_u);
    if (n_processed > 0) fsqlv_ensure_indexes(st, ids, n_claim);
    free(ids);

    sqlite3_result_int(ctx, n_processed);
}

/* ------------------------------------------------------------------ */
/* fractal_chunk_text(text, size, overlap [, mode])                    */
/* ------------------------------------------------------------------ */
/* Splits text into chunks of at most `size` characters, as a JSON array of {"no","start","end","text"}. Positions are character (code point)
 * offsets, end exclusive, and text is the slice [start, end) of the input. The result is the same on every FractalSQL host: the algorithm
 * below is the specification, and each host's test pins it with the same inputs.
 *
 *   mode "fixed"      one span, the whole text, split every size - overlap characters.
 *   mode "paragraph"  (default) the text is cut into paragraphs at paragraph breaks (a run of whitespace characters -- space, tab, CR, LF --
 *                     that contains at least two LF) and consecutive paragraphs are packed into a chunk while the chunk stays within size.
 *   mode "sentence"   the same with sentences: a sentence ends after a run of '.', '!' or '?' that is followed by whitespace or the end of the
 *                     text, and a paragraph break also ends one.
 * A unit (paragraph or sentence) never includes the whitespace around it, a chunk runs from the start of its first unit to the end of its last
 * (so it keeps the separators between them), and a unit longer than size is split like a fixed span, with overlap characters shared between
 * neighbours. Overlap applies only inside a split unit or in fixed mode. Characters are UTF-8 code points; a byte that is not valid UTF-8 counts as
 * one character. NULL text gives NULL; empty or all-whitespace text gives [] (fixed mode keeps whitespace).
 * size is 1..100000, overlap 0..size-1, and at most 100000 chunks are produced. */
#define FSQLV_CHUNK_MAX_SIZE   100000
#define FSQLV_CHUNK_MAX_CHUNKS 100000
#define FSQLV_CHUNK_MAX_OUT    (64 * 1024 * 1024)   /* the whole JSON result: size x chunks would otherwise reach gigabytes */

typedef struct { size_t *cp; size_t n; const unsigned char *t; size_t blen; } FsqlvCps;

static int fsqlv_cps_build(FsqlvCps *c, const unsigned char *t, size_t blen) {
    c->t = t; c->blen = blen; c->n = 0;
    c->cp = (size_t *)malloc((blen + 1) * sizeof(size_t));
    if (!c->cp) return -1;
    size_t i = 0;
    while (i < blen) {
        c->cp[c->n++] = i;
        unsigned char b = t[i];
        size_t len = b < 0x80 ? 1 : (b >= 0xF0 && b <= 0xF4) ? 4 : (b >= 0xE0) ? 3 : (b >= 0xC2) ? 2 : 1;
        if (b >= 0xF5) len = 1;
        size_t k = 1;
        while (k < len && i + k < blen && (t[i + k] & 0xC0) == 0x80) k++;
        i += (k == len) ? len : 1;       /* a truncated or invalid sequence is one character per byte */
    }
    c->cp[c->n] = blen;
    return 0;
}

static int fsqlv_is_ws(unsigned char b) { return b == ' ' || b == '\t' || b == '\r' || b == '\n'; }

/* The character at index i as a single byte when it is ASCII, else 0xFF. */
static unsigned char fsqlv_cp_ascii(const FsqlvCps *c, size_t i) {
    size_t b = c->cp[i];
    return c->t[b] < 0x80 ? c->t[b] : 0xFF;
}

static void fsqlv_chunk_emit(sqlite3_str *o, const FsqlvCps *c, size_t no, size_t a, size_t b) {
    /* SQLite's own printf has no %zu: the offsets go through %lld */
    sqlite3_str_appendf(o, "%s{\"no\":%lld,\"start\":%lld,\"end\":%lld,\"text\":\"", no ? "," : "", (long long)no, (long long)a, (long long)b);
    for (size_t i = c->cp[a]; i < c->cp[b]; i++) {
        unsigned char ch = c->t[i];
        if (ch >= 0x80) {
            /* a byte that does not belong to a well-formed UTF-8 character is written as U+FFFD, so the JSON stays valid UTF-8 */
            size_t need = ch >= 0xF0 ? 4 : ch >= 0xE0 ? 3 : 2, ln = 1;
            while (i + ln < c->cp[b] && (c->t[i + ln] & 0xC0) == 0x80 && ln < need) ln++;
            int okc = 0;
            if (ch >= 0xC2 && ch <= 0xDF) okc = ln == 2;
            else if (ch >= 0xE0 && ch <= 0xEF) okc = ln == 3 && !(ch == 0xE0 && c->t[i + 1] < 0xA0) && !(ch == 0xED && c->t[i + 1] >= 0xA0);
            else if (ch >= 0xF0 && ch <= 0xF4) okc = ln == 4 && !(ch == 0xF0 && c->t[i + 1] < 0x90) && !(ch == 0xF4 && c->t[i + 1] >= 0x90);
            if (!okc) { sqlite3_str_appendall(o, "\\ufffd"); continue; }
            sqlite3_str_append(o, (const char *)&c->t[i], (int)ln);
            i += ln - 1;
            continue;
        }
        if (ch == '"') sqlite3_str_appendall(o, "\\\"");
        else if (ch == '\\') sqlite3_str_appendall(o, "\\\\");
        else if (ch == '\n') sqlite3_str_appendall(o, "\\n");
        else if (ch == '\r') sqlite3_str_appendall(o, "\\r");
        else if (ch == '\t') sqlite3_str_appendall(o, "\\t");
        else if (ch < 0x20) sqlite3_str_appendf(o, "\\u%04x", ch);
        else sqlite3_str_append(o, (const char *)&c->t[i], 1);       /* a raw byte: UTF-8 passes through unchanged */
    }
    sqlite3_str_appendall(o, "\"}");
}

/* Emits the span [a,b) split into pieces of at most size characters, overlap shared. Returns the new chunk count, or (size_t)-1 over the cap. */
static size_t fsqlv_chunk_split(sqlite3_str *o, const FsqlvCps *c, size_t no, size_t a, size_t b, size_t size, size_t overlap) {
    size_t pos = a;
    for (;;) {
        if (no >= FSQLV_CHUNK_MAX_CHUNKS || sqlite3_str_length(o) > FSQLV_CHUNK_MAX_OUT) return (size_t)-1;
        size_t e = pos + size < b ? pos + size : b;
        fsqlv_chunk_emit(o, c, no++, pos, e);
        if (e >= b) break;
        pos = e - overlap;
    }
    return no;
}

static void fsqlv_chunk_fn(sqlite3_context *ctx, int argc, sqlite3_value **argv) {
    if (sqlite3_value_type(argv[0]) == SQLITE_NULL) { sqlite3_result_null(ctx); return; }
    if (sqlite3_value_type(argv[1]) == SQLITE_NULL || sqlite3_value_type(argv[2]) == SQLITE_NULL) {
        sqlite3_result_error(ctx, "fractal_chunk_text: size and overlap must not be NULL", -1);
        return;
    }
    sqlite3_int64 size = sqlite3_value_int64(argv[1]), overlap = sqlite3_value_int64(argv[2]);
    const char *mode = argc > 3 && sqlite3_value_type(argv[3]) != SQLITE_NULL ? (const char *)sqlite3_value_text(argv[3]) : "paragraph";
    if (!mode) { sqlite3_result_error_nomem(ctx); return; }
    int m = !strcmp(mode, "fixed") ? 0 : !strcmp(mode, "paragraph") ? 1 : !strcmp(mode, "sentence") ? 2 : -1;
    if (m < 0) { sqlite3_result_error(ctx, "fractal_chunk_text: mode must be one of: fixed, paragraph, sentence", -1); return; }
    if (size < 1 || size > FSQLV_CHUNK_MAX_SIZE) { sqlite3_result_error(ctx, "fractal_chunk_text: size must be 1..100000", -1); return; }
    if (overlap < 0 || overlap >= size) { sqlite3_result_error(ctx, "fractal_chunk_text: overlap must be 0..size-1", -1); return; }
    const unsigned char *t = sqlite3_value_text(argv[0]);
    size_t blen = (size_t)sqlite3_value_bytes(argv[0]);
    FsqlvCps c;
    if (!t || fsqlv_cps_build(&c, t, blen) != 0) { sqlite3_result_error_nomem(ctx); return; }
    sqlite3_str *o = sqlite3_str_new(NULL);
    sqlite3_str_appendall(o, "[");
    size_t no = 0, S = (size_t)size, V = (size_t)overlap, n = c.n;
    int over = 0;
    if (m == 0) {
        if (n > 0) { no = fsqlv_chunk_split(o, &c, 0, 0, n, S, V); over = no == (size_t)-1; }
    } else {
        /* units: [ua, ub) pairs, found in one pass; a chunk packs consecutive units */
        size_t cur_a = 0, cur_b = 0; int have = 0;
        size_t i = 0;
        while (i < n && !over) {
            while (i < n && fsqlv_is_ws(fsqlv_cp_ascii(&c, i))) i++;
            if (i >= n) break;
            size_t ua = i, ub;
            for (;;) {                       /* extend to the end of the unit */
                if (i >= n) { ub = n; break; }
                unsigned char ch = fsqlv_cp_ascii(&c, i);
                if (fsqlv_is_ws(ch)) {       /* whitespace: is it a paragraph break, or (sentence mode) just a separator? */
                    size_t j = i; int lf = 0;
                    while (j < n && fsqlv_is_ws(fsqlv_cp_ascii(&c, j))) { if (fsqlv_cp_ascii(&c, j) == '\n') lf++; j++; }
                    if (lf >= 2) { ub = i; i = j; goto have_unit; }
                    i = j;
                    continue;
                }
                i++;
                if (m == 2 && (ch == '.' || ch == '!' || ch == '?')) {
                    while (i < n && (fsqlv_cp_ascii(&c, i) == '.' || fsqlv_cp_ascii(&c, i) == '!' || fsqlv_cp_ascii(&c, i) == '?')) i++;
                    if (i >= n || fsqlv_is_ws(fsqlv_cp_ascii(&c, i))) { ub = i; goto have_unit; }
                }
            }
have_unit:
            /* the unit [ua, ub) with trailing whitespace trimmed */
            while (ub > ua && fsqlv_is_ws(fsqlv_cp_ascii(&c, ub - 1))) ub--;
            if (ub == ua) continue;
            if (ub - ua > S) {               /* longer than a chunk: flush, then split it */
                if (have) { fsqlv_chunk_emit(o, &c, no++, cur_a, cur_b); have = 0; }
                no = fsqlv_chunk_split(o, &c, no, ua, ub, S, V);
                if (no == (size_t)-1) over = 1;
            } else if (!have) { cur_a = ua; cur_b = ub; have = 1; }
            else if (ub - cur_a <= S) { cur_b = ub; }
            else { fsqlv_chunk_emit(o, &c, no++, cur_a, cur_b); cur_a = ua; cur_b = ub; }
            if (no >= FSQLV_CHUNK_MAX_CHUNKS || sqlite3_str_length(o) > FSQLV_CHUNK_MAX_OUT) over = 1;
        }
        if (have && !over) fsqlv_chunk_emit(o, &c, no++, cur_a, cur_b);
    }
    free(c.cp);
    sqlite3_str_appendall(o, "]");
    if (over) {
        char *junk = sqlite3_str_finish(o); sqlite3_free(junk);
        sqlite3_result_error(ctx, "fractal_chunk_text: more than 100000 chunks or 64 MiB of output (raise size or lower overlap)", -1);
        return;
    }
    int bad = sqlite3_str_errcode(o);
    char *res = sqlite3_str_finish(o);
    if (bad || !res) { sqlite3_free(res); sqlite3_result_error_nomem(ctx); return; }
    sqlite3_result_text(ctx, res, -1, sqlite3_free);
}

/* ------------------------------------------------------------------ */
/* Registration                                                        */
/* ------------------------------------------------------------------ */

int fsql_vectorizer_register(sqlite3 *db, FsqlState *st) {
    /* None of this surface is DETERMINISTIC (network I/O, queue
     * mutation, clock reads), and none of it is INNOCUOUS: it sends
     * data to a configured endpoint and mutates the user's tables. */
    const int flags = SQLITE_UTF8;
    int rc;

    struct { const char *name; int narg; void *fn; } fns[] = {
        { "fractal_vectorizer_create",       -1, (void *)&fsqlv_create_fn  },
        { "fractal_vectorizer_pause",         1, (void *)&fsqlv_pause_fn   },
        { "fractal_vectorizer_resume",        1, (void *)&fsqlv_resume_fn  },
        { "fractal_vectorizer_drop",          1, (void *)&fsqlv_drop_fn    },
        { "fractal_vectorizer_process_queue", -1, (void *)&fsqlv_process_fn },
        { "fractal_embed",                    1, (void *)&fsqlv_embed_fn   },
    };
    /* fractal_chunk_text is pure: the same input gives the same chunks every time. */
    if ((rc = sqlite3_create_function_v2(db, "fractal_chunk_text", 3, SQLITE_UTF8 | SQLITE_DETERMINISTIC, st, fsqlv_chunk_fn, NULL, NULL, NULL)) != SQLITE_OK) return rc;
    if ((rc = sqlite3_create_function_v2(db, "fractal_chunk_text", 4, SQLITE_UTF8 | SQLITE_DETERMINISTIC, st, fsqlv_chunk_fn, NULL, NULL, NULL)) != SQLITE_OK) return rc;
    for (size_t i = 0; i < sizeof(fns) / sizeof(fns[0]); i++) {
        rc = sqlite3_create_function_v2(db, fns[i].name, fns[i].narg,
                                        flags, st,
                                        (void (*)(sqlite3_context *, int,
                                                  sqlite3_value **))fns[i].fn,
                                        NULL, NULL, NULL);
        if (rc != SQLITE_OK) return rc;
    }
    return SQLITE_OK;
}