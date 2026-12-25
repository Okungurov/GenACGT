// SAM records on stdin, to stdout with the read group named NAME: `RG:Z:<anything>.<build>` becomes `RG:Z:NAME.<build>`
// (a value with no dot becomes NAME). For the test runs' MD5 (22 December 2026): the app came to name the read group by the
// kit's own ID where it had the folder's name, which changed every record's text and nothing in the alignment.
// cc -O2 -o rg_as rg_as.c;  samtools view x.bam | ./rg_as nebula-35.4x | md5
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: rg_as NAME\n"); return 2; }
    size_t name = strlen(argv[1]), cap = 0; char *line = NULL; ssize_t n;
    setvbuf(stdin, NULL, _IOFBF, 1 << 20); setvbuf(stdout, NULL, _IOFBF, 1 << 20);
    while ((n = getline(&line, &cap, stdin)) > 0) {
        char *tag = memmem(line, n, "\tRG:Z:", 6);
        if (!tag) { fwrite(line, 1, n, stdout); continue; }
        char *value = tag + 6, *stop = line + n, *end = value, *dot = NULL;
        while (end < stop && *end != '\t' && *end != '\n') { if (*end == '.') dot = end; end++; }
        char *rest = dot ? dot : end;
        fwrite(line, 1, value - line, stdout); fwrite(argv[1], 1, name, stdout); fwrite(rest, 1, stop - rest, stdout);
    }
    return ferror(stdin) || fflush(stdout) || ferror(stdout) ? 1 : 0;
}
