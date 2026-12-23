// What does macOS do with a hook from os_log_set_hook? Prints facts, asserts nothing.
#include <Block.h>
#include <dispatch/dispatch.h>
#include <os/log.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
typedef void (^hook_t)(os_log_type_t type, void *message);
extern hook_t os_log_set_hook(os_log_type_t level, hook_t hook);
extern char *os_log_copy_message_string(void *message);
static os_log_t lg;
static void enabled(const char *when)
{
	printf("%-28s debug %d info %d | default log: debug %d info %d\n", when, os_log_type_enabled(lg, OS_LOG_TYPE_DEBUG),
		os_log_type_enabled(lg, OS_LOG_TYPE_INFO), os_log_type_enabled(OS_LOG_DEFAULT, OS_LOG_TYPE_DEBUG),
		os_log_type_enabled(OS_LOG_DEFAULT, OS_LOG_TYPE_INFO));
}
// static: a block can't refer to a local array
static int seen[256];
static void levels(os_log_type_t level)
{
	memset(seen, 0, sizeof seen);
	hook_t old = os_log_set_hook(level, ^(os_log_type_t t, void *m) { (void)m; seen[t]++; });
	os_log_with_type(lg, OS_LOG_TYPE_DEBUG, "l"); os_log_with_type(lg, OS_LOG_TYPE_INFO, "l"); os_log_with_type(lg, OS_LOG_TYPE_DEFAULT, "l");
	os_log_with_type(lg, OS_LOG_TYPE_ERROR, "l"); os_log_with_type(lg, OS_LOG_TYPE_FAULT, "l");
	printf("hook level %#x: called for debug %d info %d default %d error %d fault %d\n", level, seen[2], seen[1], seen[0], seen[16], seen[17]);
	char w[40]; snprintf(w, sizeof w, "while level %#x is set:", level); enabled(w);
	hook_t mine = os_log_set_hook(OS_LOG_TYPE_DEFAULT, old); if (mine) Block_release(mine);
}
int main(void)
{
	setvbuf(stdout, NULL, _IONBF, 0);
	lg = os_log_create("org.darlinghq.probe", "hook");
	enabled("no hook:");
	levels(OS_LOG_TYPE_DEBUG); levels(OS_LOG_TYPE_INFO); levels(OS_LOG_TYPE_DEFAULT); levels(OS_LOG_TYPE_ERROR); levels(OS_LOG_TYPE_FAULT);
	enabled("after the hooks:");
	__block int depth = 0, calls = 0, deepest = 0;
	os_log_set_hook(OS_LOG_TYPE_DEFAULT, ^(os_log_type_t t, void *m) {
		(void)t; char *s = os_log_copy_message_string(m); calls++; depth++; if (depth > deepest) deepest = depth;
		printf("nested: call %d depth %d \"%s\"\n", calls, depth, s ? s : "(null)"); free(s);
		if (calls < 4) os_log_error(lg, "inside %d", calls);
		depth--;
	});
	os_log_error(lg, "outer");
	usleep(300000);
	printf("nested: %d calls, deepest %d\n", calls, deepest);
	return 0;
}
