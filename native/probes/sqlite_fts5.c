#include <sqlite3.h>
#include <stdio.h>

static int probe(int force_error) {
    sqlite3 *db = NULL;
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_open(":memory:", &db);
    if (rc != SQLITE_OK) goto done;
    if (force_error) {
        rc = sqlite3_exec(db, "not valid SQL", NULL, NULL, NULL);
        if (rc == SQLITE_OK) {
            rc = SQLITE_ERROR;
            goto done;
        }
        rc = SQLITE_OK;
        goto done;
    }
    if (!sqlite3_compileoption_used("ENABLE_FTS5")) {
        rc = SQLITE_ERROR;
        goto done;
    }
    rc = sqlite3_exec(db, "CREATE VIRTUAL TABLE probe USING fts5(body)", NULL, NULL, NULL);
    if (rc != SQLITE_OK) goto done;
    rc = sqlite3_prepare_v2(db, "SELECT count(*) FROM probe", -1, &stmt, NULL);
    if (rc != SQLITE_OK) goto done;
    rc = sqlite3_step(stmt);
    if (rc == SQLITE_ROW) rc = SQLITE_OK;

done:
    if (stmt != NULL) {
        int final_rc = sqlite3_finalize(stmt);
        if (rc == SQLITE_OK && final_rc != SQLITE_OK) rc = final_rc;
    }
    if (db != NULL) {
        int close_rc = sqlite3_close(db);
        if (rc == SQLITE_OK && close_rc != SQLITE_OK) rc = close_rc;
    }
    return rc;
}

int main(void) {
    int ok = probe(0);
    if (ok != SQLITE_OK) {
        fprintf(stderr, "SQLite FTS5 success probe failed: %s\n", sqlite3_errstr(ok));
        return 1;
    }
    int expected_error = probe(1);
    if (expected_error != SQLITE_OK) {
        fprintf(stderr, "SQLite error-path cleanup failed: %s\n", sqlite3_errstr(expected_error));
        return 1;
    }
    printf("SQLite %s with FTS5; error cleanup passed\n", sqlite3_libversion());
    return 0;
}
