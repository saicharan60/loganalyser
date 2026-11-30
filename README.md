Passing the log files


# as arguments (globs and .gz work)
~/scripts/logscan.sh app.log /var/log/app/*.log worker.log.gz
# or through a variable
LOG_FILES="a.log b.log" ~/scripts/logscan.sh
What it checks

For each file it counts and shows the matching lines, with line numbers, for these categories:

error: error, fatal, critical, failed, panic and similar words.
warn: warn, deprecated, retry, slow.
cause: "caused by", "root cause", "reason:", "due to", "unable to".
notfound: "no such file", "file not found", ENOENT, 404.
perm: permission denied, 401, 403, EACCES.
network: connection refused, timeout, DNS, SSL, broken pipe.
resource: out of memory, no space left, too many open files, segfault.
exception: tracebacks and stack traces.
After the categories it also prints:

the top repeated error messages, with timestamps and numbers stripped so identical errors group together;
the first and last error lines, to show when the problem started;
a warning if one of the files you passed doesn't exist or can't be read.
Options (each also has an environment variable)

Flag	Variable	Purpose
-k error,notfound
CATEGORIES
Check only some categories
-c 3
CONTEXT
Show 3 lines around each match
-t 5000
TAIL_LINES
Scan only the last 5000 lines
-s "2026-11-30 16:"
SINCE_PATTERN
Start from the first line matching a regex
-p "payment|order"
EXTRA_PATTERN
Add your own regex
-S
SUMMARY_ONLY=1
Show counts and top messages only
-m / -n
MAX_MATCHES / TOP_N
Limit how many matches and repeated messages are shown
-o report.txt
Also save the report to a file
The script exits with 1 if it finds errors or a file is missing, so you can use it in other scripts. It works with the bash that ships with macOS and with Linux.

Example for a quick look at a recent incident:


~/scripts/logscan.sh -k error,notfound,cause -c 2 -t 20000 app.log
If you want to run it as logscan from anywhere, add export PATH="$HOME/scripts:$PATH" to ~/.zshrc and rename or symlink the file.
