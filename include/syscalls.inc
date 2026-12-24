; Linux x86-64 system call numbers and the constants that go with them.
; `make test` checks the SYS_ numbers against the kernel headers when present.

%define SYS_read            0
%define SYS_write           1
%define SYS_close           3
%define SYS_mmap            9
%define SYS_mprotect        10
%define SYS_rt_sigaction    13
%define SYS_rt_sigprocmask  14
%define SYS_ioctl           16
%define SYS_nanosleep       35
%define SYS_getpid          39
%define SYS_socket          41
%define SYS_accept4         288
%define SYS_sendto          44
%define SYS_shutdown        48
%define SYS_bind            49
%define SYS_listen          50
%define SYS_setsockopt      54
%define SYS_fork            57
%define SYS_wait4           61
%define SYS_kill            62
%define SYS_getppid         110
%define SYS_rt_sigtimedwait 128
%define SYS_prctl           157
%define SYS_clock_gettime   228
%define SYS_exit_group      231
%define SYS_openat          257

%define EINTR         4
%define EIO           5
%define E2BIG         7
%define EAGAIN        11
%define ENOMEM        12
%define EINVAL        22
%define ECONNABORTED  103

%define AT_FDCWD      -100
%define O_RDONLY      0
%define O_CLOEXEC     0x80000

%define PROT_NONE     0
%define PROT_READ     1
%define PROT_WRITE    2
%define MAP_PRIVATE   0x02
%define MAP_ANONYMOUS 0x20

%define AF_INET       2
%define SOCK_STREAM   1
%define SOCK_CLOEXEC  0x80000
%define SOL_SOCKET    1
%define SO_REUSEADDR  2
%define SO_RCVTIMEO   20
%define SO_SNDTIMEO   21
%define SHUT_WR       1
%define MSG_NOSIGNAL  0x4000
%define MSG_MORE      0x8000

%define SIGINT        2
%define SIGKILL       9
%define SIGSEGV       11
%define SIGPIPE       13
%define SIGTERM       15
%define SIGCHLD       17
%define SIG_BLOCK     0
%define SIG_UNBLOCK   1
%define SIG_DFL       0
%define SIG_IGN       1
%define SIGSET_SIZE   8

%define WNOHANG           1
%define PR_SET_PDEATHSIG  1
%define CLOCK_REALTIME    0
%define CLOCK_MONOTONIC   1
%define TCGETS            0x5401
