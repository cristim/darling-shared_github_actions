/* crashtrace <command>...: follows all descendants and prints registers and frames of fatal signals */
#define _GNU_SOURCE
#include <elf.h>
#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ptrace.h>
#include <sys/uio.h>
#include <sys/user.h>
#include <sys/wait.h>
#include <unistd.h>

static int peek(pid_t p, uint64_t a, void *b, size_t n)
{
	struct iovec l = { b, n }, r = { (void *)a, n };
	return process_vm_readv(p, &l, 1, &r, 1, 0) == (ssize_t)n;
}

static void where(pid_t p, const char *tag, uint64_t a)
{
	char path[64], line[1024];
	snprintf(path, sizeof path, "/proc/%d/maps", p);
	FILE *f = fopen(path, "r");
	while (f && fgets(line, sizeof line, f)) {
		uint64_t s, e, off; int n = 0;
		if (sscanf(line, "%lx-%lx %*s %lx %*s %*s %n", &s, &e, &off, &n) == 3 && a >= s && a < e) {
			line[strcspn(line, "\n")] = 0;
			printf("  %s %#lx file+%#lx %s\n", tag, a, a - s + off, line + n);
			fclose(f);
			return;
		}
	}
	if (f) fclose(f);
	printf("  %s %#lx unmapped\n", tag, a);
}

static void dump(pid_t p, int sig)
{
	siginfo_t si;
	struct user_regs_struct r;
	struct iovec v = { &r, sizeof r };
	uint64_t pc, sp, fp, frame[2];
	char name[64] = "", path[64];

	snprintf(path, sizeof path, "/proc/%d/comm", p);
	FILE *f = fopen(path, "r");
	if (f) { if (fgets(name, sizeof name, f)) name[strcspn(name, "\n")] = 0; fclose(f); }
	if (ptrace(PTRACE_GETSIGINFO, p, 0, &si) || ptrace(PTRACE_GETREGSET, p, NT_PRSTATUS, &v)) return;
	printf("== pid %d %s signal %d code %d addr %p\n", p, name, sig, si.si_code, si.si_addr);
	const uint64_t *w = (const uint64_t *)&r;
	for (size_t i = 0; i < v.iov_len / 8; i++) printf(" r%zu=%#lx%s", i, w[i], i % 6 == 5 ? "\n" : "");
	puts("");
#ifdef __x86_64__
	pc = r.rip; sp = r.rsp; fp = r.rbp;
#else
	pc = r.pc; sp = r.sp; fp = r.regs[29];
	where(p, "lr", r.regs[30]);
#endif
	where(p, "pc", pc);
	for (int i = 0; i < 40 && fp && peek(p, fp, frame, 16); i++) {
		where(p, "frame", frame[1]);
		if (frame[0] <= fp) break;
		fp = frame[0];
	}
	for (int i = 0; i < 48; i++) {
		uint64_t x;
		if (!peek(p, sp + 8 * i, &x, 8)) break;
		printf(" s%d=%#lx%s", i, x, i % 6 == 5 ? "\n" : "");
	}
	puts("");
	for (int i = 0; i < 8; i++) {
		uint64_t x;
		char s[81] = "";
		if (peek(p, sp + 8 * i, &x, 8) && peek(p, x, s, 80) && s[0] >= ' ' && s[0] < 127) printf("  string s%d: %.80s\n", i, s);
	}
	fflush(stdout);
}

int main(int argc, char **argv)
{
	const long opts = PTRACE_O_TRACEFORK | PTRACE_O_TRACEVFORK | PTRACE_O_TRACECLONE | PTRACE_O_TRACEEXEC;
	int st, dumps = 0;
	pid_t p = fork();

	if (argc < 2) return 2;
	if (p == 0) {
		ptrace(PTRACE_TRACEME, 0, 0, 0);
		raise(SIGSTOP);
		execvp(argv[1], argv + 1);
		_exit(127);
	}
	waitpid(p, &st, 0);
	ptrace(PTRACE_SETOPTIONS, p, 0, opts);
	ptrace(PTRACE_CONT, p, 0, 0);
	while ((p = waitpid(-1, &st, __WALL)) > 0 || errno == EINTR) {
		if (p <= 0 || !WIFSTOPPED(st)) continue;
		int sig = WSTOPSIG(st);
		if (st >> 16 || sig == SIGSTOP) sig = 0;
		else if ((sig == SIGSEGV || sig == SIGBUS || sig == SIGILL || sig == SIGABRT || sig == SIGTRAP || sig == SIGFPE) && dumps++ < 12)
			dump(p, sig);
		ptrace(PTRACE_CONT, p, 0, sig);
	}
	return 0;
}
