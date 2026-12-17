/*
 * celestial-sddm-auth - authenticated root entry for the SDDM login screen's
 * Restart options menu.
 *
 * The SDDM greeter runs as the unprivileged "sddm" user and no polkit agent
 * runs before login, so the existing polkit path cannot prompt there. This
 * tiny root helper reads the administrator password from standard input (the
 * greeter asks for it with kdialog; it never travels in argv), verifies it
 * with PAM (pam_unix on the "celestial-restart" service) and checks that the
 * account is in the sudo group. It then runs
 * /usr/libexec/celestial-restart-helper with a fixed action name. The shell
 * script is not privileged: only this small binary carries the setuid bit.
 *
 * usage: celestial-sddm-auth ACTION USER < password
 *   ACTION is userspace, kernel, sddm, full or reboot.
 */
#define _GNU_SOURCE

#include <errno.h>
#include <grp.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

static char *auth_password;

static void wipe(char *buf, size_t len)
{
	volatile char *p = buf;

	while (len-- > 0)
		*p++ = 0;
}

static int read_password(char *buf, size_t cap)
{
	size_t len = 0;
	char c;

	while (len + 1 < cap) {
		ssize_t n = read(STDIN_FILENO, &c, 1);

		if (n < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (n == 0 || c == '\n')
			break;
		if (c == '\r')
			continue;
		buf[len++] = c;
	}
	buf[len] = 0;
	return 0;
}

static int pam_conv_fn(int num_msg, const struct pam_message **msg,
		       struct pam_response **resp, void *data)
{
	struct pam_response *reply;
	int i;

	(void)data;
	if (num_msg <= 0 || !msg || !resp)
		return PAM_CONV_ERR;
	reply = calloc((size_t)num_msg, sizeof(*reply));
	if (!reply)
		return PAM_BUF_ERR;
	for (i = 0; i < num_msg; i++) {
		const struct pam_message *m = msg[i];

		if (!m) {
			reply[i].resp = NULL;
			continue;
		}
		switch (m->msg_style) {
		case PAM_PROMPT_ECHO_OFF:
		case PAM_PROMPT_ECHO_ON:
			reply[i].resp = strdup(auth_password ? auth_password : "");
			if (!reply[i].resp) {
				for (int j = 0; j < i; j++)
					free(reply[j].resp);
				free(reply);
				return PAM_BUF_ERR;
			}
			break;
		case PAM_ERROR_MSG:
		case PAM_TEXT_INFO:
			if (m->msg)
				fprintf(stderr, "%s\n", m->msg);
			reply[i].resp = NULL;
			break;
		default:
			for (int j = 0; j < i; j++)
				free(reply[j].resp);
			free(reply);
			return PAM_CONV_ERR;
		}
	}
	*resp = reply;
	return PAM_SUCCESS;
}

static const char *helper_action(const char *action)
{
	if (!action)
		return NULL;
	if (strcmp(action, "userspace") == 0 || strcmp(action, "kernel") == 0 ||
	    strcmp(action, "sddm") == 0)
		return action;
	if (strcmp(action, "full") == 0 || strcmp(action, "reboot") == 0)
		return "reboot";
	return NULL;
}

static int in_admin_group(const char *user, uid_t uid, gid_t gid)
{
	struct group *grp;
	gid_t small[32];
	int ngroups = (int)(sizeof(small) / sizeof(small[0]));
	int ok = 0;

	if (uid == 0)
		return 0; /* the root account is not a login-screen admin account */
	grp = getgrnam("sudo");
	if (!grp)
		return 0;
	if (getgrouplist(user, gid, small, &ngroups) < 0) {
		gid_t *big = calloc((size_t)ngroups, sizeof(gid_t));

		if (!big)
			return 0;
		if (getgrouplist(user, gid, big, &ngroups) >= 0) {
			for (int i = 0; i < ngroups; i++)
				if (big[i] == grp->gr_gid)
					ok = 1;
		}
		free(big);
		return ok;
	}
	for (int i = 0; i < ngroups; i++)
		if (small[i] == grp->gr_gid)
			ok = 1;
	return ok;
}

int main(int argc, char **argv)
{
	const char *action;
	const char *user;
	char password[1024];
	struct passwd *pw;
	int rc = 1;

	if (geteuid() != 0) {
		fprintf(stderr,
			"celestial-sddm-auth: must be root: mode 4755 root root\n");
		return 1;
	}
	if (argc != 3) {
		fprintf(stderr,
			"usage: celestial-sddm-auth ACTION USER < password\n");
		return 2;
	}
	action = helper_action(argv[1]);
	if (!action) {
		fprintf(stderr, "celestial-sddm-auth: unknown action: %s\n",
			argv[1] ? argv[1] : "(none)");
		return 2;
	}
	user = argv[2];
	pw = getpwnam(user);
	if (!pw || !user[0]) {
		fprintf(stderr, "celestial-sddm-auth: unknown account: %s\n",
			user ? user : "(none)");
		return 1;
	}

	/* Root callers (tests, recovery) need no password; they can already run
	 * the helper directly. Everybody else must authenticate with PAM. */
	if (getuid() != 0) {
		pam_handle_t *pamh = NULL;
		struct pam_conv conv = { pam_conv_fn, NULL };

		if (!in_admin_group(user, pw->pw_uid, pw->pw_gid)) {
			fprintf(stderr,
				"%s is not an administrator account (sudo group).\n",
				user);
			return 1;
		}
		if (read_password(password, sizeof(password)) != 0) {
			fprintf(stderr, "could not read the password.\n");
			return 1;
		}
		if (!password[0]) {
			wipe(password, sizeof(password));
			fprintf(stderr, "No password was given.\n");
			return 1;
		}
		auth_password = password;
		if (pam_start("celestial-restart", user, &conv, &pamh) !=
		    PAM_SUCCESS) {
			wipe(password, sizeof(password));
			fprintf(stderr, "could not start PAM.\n");
			return 1;
		}
		rc = pam_authenticate(pamh, 0);
		if (rc == PAM_SUCCESS)
			rc = pam_acct_mgmt(pamh, 0);
		pam_end(pamh, rc);
		auth_password = NULL;
		wipe(password, sizeof(password));
		if (rc != PAM_SUCCESS) {
			fprintf(stderr,
				"Authentication failed for %s. The password was wrong or the account cannot log in.\n",
				user);
			return 1;
		}
	}

	/* Clean environment, full root credentials, then the existing helper. */
	clearenv();
	setenv("PATH",
	       "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
	       1);
	setenv("HOME", "/root", 1);
	setenv("TERM", "linux", 1);
	setgroups(0, NULL);
	if (setgid(0) != 0 || setuid(0) != 0) {
		fprintf(stderr, "celestial-sddm-auth: cannot switch to root: %s\n",
			strerror(errno));
		return 1;
	}
	execl("/usr/libexec/celestial-restart-helper",
	      "celestial-restart-helper", action, (char *)NULL);
	fprintf(stderr, "celestial-sddm-auth: cannot run the helper: %s\n",
		strerror(errno));
	return 127;
}
