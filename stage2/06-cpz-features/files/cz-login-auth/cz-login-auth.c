/* cz-login-auth — the PAM authentication step for cz-login, in C.
 *
 * The Python binding (PAM.so) mis-frames the conversation's reply on aarch64:
 * the callback runs and answers correctly, but libpam receives the answer as a
 * failed conversation ("conversation failed / could not identify password"),
 * so a correct password is refused. Reproduced on the device: the callback
 * delivered the right password and pam_unix still failed. Doing this one step
 * in C removes the binding from the authentication path entirely.
 *
 * Usage: cz-login-auth <username>
 *   stdin:  the password, one line (no trailing newline is required)
 *   exit:   0 = PAM accepted, 1 = refused, 2 = usage/setup error
 *
 * No password ever appears on the command line or in the environment.
 */
#include <security/pam_appl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* The conversation answers only the echo-off prompt with the password. */
static char g_password[512];

static int converse(int num_msg, const struct pam_message **msg,
                    struct pam_response **resp, void *appdata) {
    (void)appdata;
    struct pam_response *r = calloc((size_t)num_msg, sizeof(*r));
    if (!r)
        return PAM_CONV_ERR;
    for (int i = 0; i < num_msg; i++) {
        if (msg[i]->msg_style == PAM_PROMPT_ECHO_OFF && g_password[0]) {
            r[i].resp = strdup(g_password);
            if (!r[i].resp) {
                for (int j = 0; j < i; j++)
                    free(r[j].resp);
                free(r);
                return PAM_CONV_ERR;
            }
        } else {
            r[i].resp = NULL;
        }
        r[i].resp_retcode = 0;
    }
    *resp = r;
    return PAM_SUCCESS;
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s <username>\n", argv[0]);
        return 2;
    }
    const char *user = argv[1];

    /* Read the password from stdin, one line. */
    if (!fgets(g_password, sizeof(g_password), stdin)) {
        fprintf(stderr, "cz-login-auth: no password on stdin\n");
        return 2;
    }
    g_password[strcspn(g_password, "\r\n")] = '\0';

    static struct pam_conv conv = { converse, NULL };
    pam_handle_t *pamh = NULL;
    int rc = pam_start("login", user, &conv, &pamh);
    if (rc != PAM_SUCCESS) {
        fprintf(stderr, "cz-login-auth: pam_start: %s\n", pam_strerror(pamh, rc));
        return 2;
    }
    rc = pam_authenticate(pamh, 0);
    int ok = (rc == PAM_SUCCESS);
    if (ok) {
        rc = pam_acct_mgmt(pamh, 0);
        ok = (rc == PAM_SUCCESS);
    }
    /* Wipe the copy before returning. */
    memset(g_password, 0, sizeof(g_password));
    pam_end(pamh, rc);
    return ok ? 0 : 1;
}
