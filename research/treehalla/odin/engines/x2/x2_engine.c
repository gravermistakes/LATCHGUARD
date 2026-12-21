/*
 * Minimal C interoperability shim for X2 (Odin + embedded XSB 5.1.0).
 *
 * The Odin service keeps all JSON, protocol, policy and catalog validation.
 * This shim owns only the XSB lifecycle and fixed-predicate query boundary:
 *   x2_engine_init(program_path, work_dir)  -- xsb_init_string + consult
 *   x2_engine_authorize(query)              -- one deterministic query
 *   x2_engine_shutdown()                    -- xsb_close
 *
 * Untrusted data arrives in the query only as service-generated lowercase
 * hex atoms, and the query is consumed by a fixed trusted XSB predicate in
 * <install root>/prolog/policy.pl. XSB's startup/compile/query messages are
 * redirected away from stdout/stderr so the MCP protocol stream stays intact.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "cinterf.h"

#ifndef X2_XSB_HOME
#define X2_XSB_HOME ""
#endif

#define X2_UNAVAILABLE 0
#define X2_PERMIT 1
#define X2_DENY 2

static int x2_ready = 0;
static int x2_inited = 0;
static char x2_last_error[512];

static void x2_set_error(const char *kind, const char *message) {
    snprintf(x2_last_error, sizeof(x2_last_error), "%s: %s",
             kind ? kind : "error", message ? message : "unknown error");
}

typedef struct {
    int saved_out;
    int saved_err;
    int null_fd;
    int active;
} quiet_ctx;

static int quiet_begin(quiet_ctx *q) {
    q->saved_out = -1;
    q->saved_err = -1;
    q->null_fd = -1;
    q->active = 0;
    q->saved_out = dup(STDOUT_FILENO);
    q->saved_err = dup(STDERR_FILENO);
    q->null_fd = open("/dev/null", O_WRONLY | O_CLOEXEC);
    if (q->saved_out < 0 || q->saved_err < 0 || q->null_fd < 0) {
        if (q->saved_out >= 0) close(q->saved_out);
        if (q->saved_err >= 0) close(q->saved_err);
        if (q->null_fd >= 0) close(q->null_fd);
        return 0;
    }
    if (dup2(q->null_fd, STDOUT_FILENO) < 0 ||
        dup2(q->null_fd, STDERR_FILENO) < 0) {
        dup2(q->saved_out, STDOUT_FILENO);
        dup2(q->saved_err, STDERR_FILENO);
        close(q->saved_out);
        close(q->saved_err);
        close(q->null_fd);
        return 0;
    }
    q->active = 1;
    return 1;
}

static void quiet_end(quiet_ctx *q) {
    if (!q->active) return;
    /* Flush XSB's buffered messages while descriptors still point at /dev/null. */
    fflush(NULL);
    dup2(q->saved_out, STDOUT_FILENO);
    dup2(q->saved_err, STDERR_FILENO);
    close(q->saved_out);
    close(q->saved_err);
    close(q->null_fd);
    q->active = 0;
}

static const char *resolve_xsb_home(void) {
    static char path[4096];
    const char *env = getenv("X2_XSB_HOME");
    if (env && *env) return env;
    env = getenv("TREEHALLA_TOOLING");
    if (env && *env) {
        if (snprintf(path, sizeof(path), "%s/xsb", env) < (int)sizeof(path)) {
            return path;
        }
    }
    if (X2_XSB_HOME[0] != '\0') return X2_XSB_HOME;
    return NULL;
}

int x2_engine_init(const char *program_path, const char *work_dir) {
    int status = 1;
    int cwd_changed = 0;
    char saved_cwd[4096];
    quiet_ctx q;
    int quiet_active = 0;

    x2_last_error[0] = '\0';
    if (x2_ready) {
        x2_set_error("init_error", "engine already initialized");
        return 1;
    }
    if (program_path == NULL || *program_path == '\0') {
        x2_set_error("init_error", "missing program path");
        return 1;
    }
    const char *home = resolve_xsb_home();
    if (home == NULL) {
        x2_set_error("init_error", "XSB home is not configured");
        return 1;
    }
    if (work_dir != NULL && *work_dir != '\0') {
        if (getcwd(saved_cwd, sizeof(saved_cwd)) == NULL) {
            x2_set_error("init_error", strerror(errno));
            return 1;
        }
        if (chdir(work_dir) != 0) {
            x2_set_error("init_error", strerror(errno));
            return 1;
        }
        cwd_changed = 1;
    }

    char cmdline[4096];
    if (snprintf(cmdline, sizeof(cmdline), "\"%s\"", home) >= (int)sizeof(cmdline)) {
        x2_set_error("init_error", "XSB home path is too long");
        goto cleanup;
    }

    if (!quiet_begin(&q)) {
        x2_set_error("init_error", "cannot redirect engine output");
        goto cleanup;
    }
    quiet_active = 1;
    int rc = xsb_init_string(cmdline);
    if (rc != XSB_SUCCESS) {
        char detail[512];
        snprintf(detail, sizeof(detail), "%s: %s",
                 xsb_get_init_error_type(), xsb_get_init_error_message());
        quiet_end(&q);
        quiet_active = 0;
        x2_set_error("init_error", detail);
        goto cleanup;
    }
    x2_inited = 1;

    size_t program_len = strlen(program_path);
    if (program_len > 3000) {
        x2_set_error("consult_error", "program path is too long");
        goto close_engine;
    }
    char goal[4096];
    size_t pos = (size_t)snprintf(goal, sizeof(goal), "consult('");
    for (size_t i = 0; i < program_len; i++) {
        char ch = program_path[i];
        if ((ch == '\'' || ch == '\\') && pos + 3 < sizeof(goal)) {
            goal[pos++] = '\\';
        }
        if (pos + 2 < sizeof(goal)) goal[pos++] = ch;
    }
    snprintf(goal + pos, sizeof(goal) - pos, "').");
    rc = xsb_command_string(goal);
    if (rc != XSB_SUCCESS) {
        char detail[512];
        snprintf(detail, sizeof(detail), "%s: %s",
                 xsb_get_error_type(), xsb_get_error_message());
        x2_set_error("consult_error", detail);
        goto close_engine;
    }
    quiet_end(&q);
    quiet_active = 0;
    x2_ready = 1;
    status = 0;
    goto cleanup;

close_engine:
    if (quiet_active) {
        quiet_end(&q);
        quiet_active = 0;
    }
    if (quiet_begin(&q)) {
        xsb_close();
        quiet_end(&q);
    } else {
        xsb_close();
    }
    x2_inited = 0;

cleanup:
    if (quiet_active) quiet_end(&q);
    if (cwd_changed && chdir(saved_cwd) != 0) {
        if (x2_inited) {
            quiet_ctx q2;
            if (quiet_begin(&q2)) {
                xsb_close();
                quiet_end(&q2);
            } else {
                xsb_close();
            }
            x2_inited = 0;
        }
        x2_ready = 0;
        status = 1;
        if (x2_last_error[0] == '\0') x2_set_error("init_error", "cannot restore working directory");
    }
    return status;
}

int x2_engine_authorize(const char *query) {
    x2_last_error[0] = '\0';
    if (!x2_ready || query == NULL || *query == '\0') {
        x2_set_error("unavailable", "engine is not ready");
        return X2_UNAVAILABLE;
    }
    quiet_ctx q;
    if (!quiet_begin(&q)) {
        x2_set_error("unavailable", "cannot redirect engine output");
        return X2_UNAVAILABLE;
    }
    char answer[256];
    int answer_len = 0;
    answer[0] = '\0';
    int rc = xsb_query_string_string_b((char *)query, answer,
                                       (int)sizeof(answer) - 1, &answer_len, "|");
    int result = X2_UNAVAILABLE;
    if (rc == XSB_SUCCESS) {
        char second[256];
        int second_len = 0;
        second[0] = '\0';
        int rc2 = xsb_next_string_b(second, (int)sizeof(second) - 1, &second_len, "|");
        if (rc2 == XSB_FAILURE) {
            if (strcmp(answer, "permit") == 0) {
                result = X2_PERMIT;
            } else if (strcmp(answer, "deny") == 0) {
                result = X2_DENY;
            } else {
                x2_set_error("unexpected_answer", answer);
                result = X2_UNAVAILABLE;
            }
        } else if (rc2 == XSB_SUCCESS) {
            (void)xsb_close_query();
            x2_set_error("multiple_answers", "query returned more than one answer");
            result = X2_UNAVAILABLE;
        } else if (rc2 == XSB_ERROR) {
            x2_set_error(xsb_get_error_type(), xsb_get_error_message());
            result = X2_UNAVAILABLE;
        } else {
            x2_set_error("unexpected_status", "unexpected second-answer status");
            result = X2_UNAVAILABLE;
        }
    } else if (rc == XSB_FAILURE) {
        x2_set_error("query_failed", "authorization predicate failed");
        result = X2_UNAVAILABLE;
    } else if (rc == XSB_ERROR) {
        x2_set_error(xsb_get_error_type(), xsb_get_error_message());
        result = X2_UNAVAILABLE;
    } else {
        x2_set_error("query_status", "unexpected query return status");
        result = X2_UNAVAILABLE;
    }
    quiet_end(&q);
    return result;
}

void x2_engine_shutdown(void) {
    if (x2_inited) {
        quiet_ctx q;
        if (quiet_begin(&q)) {
            xsb_close();
            quiet_end(&q);
        } else {
            xsb_close();
        }
        x2_inited = 0;
    }
    x2_ready = 0;
}

const char *x2_engine_error(void) {
    return x2_last_error;
}
