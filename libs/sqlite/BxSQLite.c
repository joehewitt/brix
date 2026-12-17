#include "include/BxSQLite.h"

#include <stddef.h>
#include <stdlib.h>
#include <time.h>

struct BxSQLiteDeadline {
    int64_t deadlineNs;
    int32_t timedOut;
};

int32_t brixSQLitePrepare(
    sqlite3* database,
    const char* sql,
    int64_t length,
    sqlite3_stmt** statement,
    int32_t* hasMore
) {
    const char* tail = NULL;
    *hasMore = 0;
    int status = sqlite3_prepare_v3(database, sql, (int)length, 0, statement, &tail);
    if (status != SQLITE_OK || !*statement || !tail) {
        return status;
    }
    int64_t remaining = length - (int64_t)(tail - sql);
    if (remaining > 0) {
        sqlite3_stmt* next = NULL;
        int nextStatus = sqlite3_prepare_v3(database, tail, (int)remaining, 0, &next, NULL);
        if (next || nextStatus != SQLITE_OK) {
            *hasMore = 1;
        }
        sqlite3_finalize(next);
    }
    return status;
}

void brixSQLiteLock(sqlite3* database) {
    sqlite3_mutex_enter(sqlite3_db_mutex(database));
}

void brixSQLiteUnlock(sqlite3* database) {
    sqlite3_mutex_leave(sqlite3_db_mutex(database));
}

int32_t brixSQLiteBindNull(sqlite3_stmt* statement, int32_t index) {
    return sqlite3_bind_null(statement, index);
}

int32_t brixSQLiteBindInt64(sqlite3_stmt* statement, int32_t index, int64_t value) {
    return sqlite3_bind_int64(statement, index, value);
}

int32_t brixSQLiteBindDouble(sqlite3_stmt* statement, int32_t index, double value) {
    return sqlite3_bind_double(statement, index, value);
}

int32_t brixSQLiteBindText(
    sqlite3_stmt* statement,
    int32_t index,
    const char* text,
    int64_t length
) {
    return sqlite3_bind_text64(
        statement,
        index,
        text,
        (sqlite3_uint64)length,
        SQLITE_TRANSIENT,
        SQLITE_UTF8
    );
}

int32_t brixSQLiteBindBlob(
    sqlite3_stmt* statement,
    int32_t index,
    const void* bytes,
    int64_t length
) {
    if (length == 0) {
        return sqlite3_bind_zeroblob(statement, index, 0);
    }
    return sqlite3_bind_blob64(statement, index, bytes, (sqlite3_uint64)length, SQLITE_TRANSIENT);
}

int32_t brixSQLiteColumnCount(sqlite3_stmt* statement) {
    return sqlite3_column_count(statement);
}

int32_t brixSQLiteReadType(sqlite3_stmt* statement, int64_t index) {
    if (index < 0 || index >= sqlite3_column_count(statement)) {
        return 0;
    }
    return sqlite3_column_type(statement, (int)index);
}

int64_t brixSQLiteReadInt64(sqlite3_stmt* statement, int64_t index, int32_t* type) {
    *type = brixSQLiteReadType(statement, index);
    if (*type != SQLITE_INTEGER) {
        return 0;
    }
    return sqlite3_column_int64(statement, (int)index);
}

double brixSQLiteReadDouble(sqlite3_stmt* statement, int64_t index, int32_t* type) {
    *type = brixSQLiteReadType(statement, index);
    if (*type != SQLITE_FLOAT && *type != SQLITE_INTEGER) {
        return 0;
    }
    return sqlite3_column_double(statement, (int)index);
}

const char* brixSQLiteReadText(
    sqlite3_stmt* statement,
    int64_t index,
    int32_t* type,
    int64_t* length
) {
    *type = brixSQLiteReadType(statement, index);
    *length = 0;
    if (*type != SQLITE_TEXT) {
        return NULL;
    }
    const unsigned char* text = sqlite3_column_text(statement, (int)index);
    *length = sqlite3_column_bytes(statement, (int)index);
    return (const char*)text;
}

const void* brixSQLiteReadBlob(
    sqlite3_stmt* statement,
    int64_t index,
    int32_t* type,
    int64_t* length
) {
    *type = brixSQLiteReadType(statement, index);
    *length = 0;
    if (*type != SQLITE_BLOB) {
        return NULL;
    }
    const void* bytes = sqlite3_column_blob(statement, (int)index);
    *length = sqlite3_column_bytes(statement, (int)index);
    return bytes;
}

static int brixSQLiteAsciiCaseEquals(const char* a, const char* b) {
    if (!a || !b) {
        return 0;
    }
    while (*a && *b) {
        unsigned char ca = (unsigned char)*a++;
        unsigned char cb = (unsigned char)*b++;
        if (ca >= 'A' && ca <= 'Z') {
            ca = (unsigned char)(ca + ('a' - 'A'));
        }
        if (cb >= 'A' && cb <= 'Z') {
            cb = (unsigned char)(cb + ('a' - 'A'));
        }
        if (ca != cb) {
            return 0;
        }
    }
    return *a == '\0' && *b == '\0';
}

static int brixSQLiteIsAllowedQueryFunction(const char* name) {
    static const char* const allowed[] = {
        "abs",
        "acos",
        "acosh",
        "asin",
        "asinh",
        "atan",
        "atan2",
        "atanh",
        "avg",
        "bm25",
        "ceil",
        "ceiling",
        "char",
        "coalesce",
        "concat",
        "concat_ws",
        "cos",
        "cosh",
        "count",
        "cume_dist",
        "date",
        "datetime",
        "degrees",
        "dense_rank",
        "exp",
        "first_value",
        "floor",
        "format",
        "glob",
        "group_concat",
        "hex",
        "highlight",
        "ifnull",
        "iif",
        "instr",
        "json",
        "json_array",
        "json_array_length",
        "json_error_position",
        "json_extract",
        "json_group_array",
        "json_group_object",
        "json_insert",
        "json_object",
        "json_patch",
        "json_pretty",
        "json_quote",
        "json_remove",
        "json_replace",
        "json_set",
        "json_type",
        "json_valid",
        "jsonb",
        "jsonb_array",
        "jsonb_extract",
        "jsonb_group_array",
        "jsonb_group_object",
        "jsonb_insert",
        "jsonb_object",
        "jsonb_patch",
        "jsonb_remove",
        "jsonb_replace",
        "jsonb_set",
        "julianday",
        "lag",
        "last_value",
        "lead",
        "length",
        "like",
        "likelihood",
        "likely",
        "ln",
        "log",
        "log10",
        "log2",
        "lower",
        "ltrim",
        "match",
        "max",
        "min",
        "mod",
        "nth_value",
        "ntile",
        "nullif",
        "octet_length",
        "percent_rank",
        "pi",
        "pow",
        "power",
        "printf",
        "quote",
        "radians",
        "rank",
        "replace",
        "round",
        "row_number",
        "rtrim",
        "sign",
        "sin",
        "sinh",
        "snippet",
        "soundex",
        "sqrt",
        "strftime",
        "string_agg",
        "substr",
        "substring",
        "sum",
        "tan",
        "tanh",
        "time",
        "timediff",
        "total",
        "trim",
        "trunc",
        "typeof",
        "unhex",
        "unicode",
        "unixepoch",
        "unlikely",
        "upper"
    };
    size_t count = sizeof(allowed) / sizeof(allowed[0]);
    for (size_t i = 0; i < count; ++i) {
        if (brixSQLiteAsciiCaseEquals(name, allowed[i])) {
            return 1;
        }
    }
    return 0;
}

static int brixSQLiteQueryOnlyAuthorizer(
    void* userData,
    int action,
    const char* arg1,
    const char* arg2,
    const char* dbName,
    const char* triggerOrView
) {
    (void)userData;
    (void)arg1;
    (void)dbName;
    (void)triggerOrView;
    switch (action) {
        case SQLITE_SELECT:
        case SQLITE_READ:
        case SQLITE_RECURSIVE:
            return SQLITE_OK;
        case SQLITE_PRAGMA:
            return (arg2 == NULL && brixSQLiteAsciiCaseEquals(arg1, "data_version"))
                ? SQLITE_OK
                : SQLITE_DENY;
        case SQLITE_FUNCTION:
            return brixSQLiteIsAllowedQueryFunction(arg2) ? SQLITE_OK : SQLITE_DENY;
        default:
            return SQLITE_DENY;
    }
}

int32_t brixSQLiteSetQueriesOnly(sqlite3* database, int32_t enabled) {
    if (!database) {
        return SQLITE_MISUSE;
    }
    return sqlite3_set_authorizer(
        database,
        enabled ? brixSQLiteQueryOnlyAuthorizer : NULL,
        NULL
    );
}

static int64_t brixSQLiteMonotonicNs(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0;
    }
    return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
}

static int brixSQLiteProgressHandler(void* userData) {
    BxSQLiteDeadline* state = (BxSQLiteDeadline*)userData;
    if (!state || state->deadlineNs <= 0) {
        return 0;
    }
    if (brixSQLiteMonotonicNs() >= state->deadlineNs) {
        state->timedOut = 1;
        return 1;
    }
    return 0;
}

BxSQLiteDeadline* brixSQLiteArmDeadline(
    sqlite3* database,
    BxSQLiteDeadline* existing,
    int64_t timeoutMs,
    int32_t vmSteps
) {
    if (!database) {
        return existing;
    }
    if (timeoutMs <= 0) {
        sqlite3_progress_handler(database, 0, NULL, NULL);
        if (existing) {
            existing->deadlineNs = 0;
            existing->timedOut = 0;
        }
        return existing;
    }
    BxSQLiteDeadline* state = existing;
    if (!state) {
        state = (BxSQLiteDeadline*)calloc(1, sizeof(BxSQLiteDeadline));
        if (!state) {
            return NULL;
        }
    }
    int64_t now = brixSQLiteMonotonicNs();
    state->deadlineNs = now + timeoutMs * 1000000LL;
    state->timedOut = 0;
    sqlite3_progress_handler(
        database,
        vmSteps > 0 ? vmSteps : 1000,
        brixSQLiteProgressHandler,
        state
    );
    return state;
}

void brixSQLiteDisarmDeadline(sqlite3* database, BxSQLiteDeadline* state) {
    if (database) {
        sqlite3_progress_handler(database, 0, NULL, NULL);
    }
    if (state) {
        state->deadlineNs = 0;
    }
}

int32_t brixSQLiteDidTimeOut(BxSQLiteDeadline* state) {
    return state ? state->timedOut : 0;
}

void brixSQLiteFreeDeadline(sqlite3* database, BxSQLiteDeadline* state) {
    if (database) {
        sqlite3_progress_handler(database, 0, NULL, NULL);
    }
    free(state);
}
