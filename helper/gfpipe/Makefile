CC := i686-w64-mingw32-gcc

gfpipe.exe: gfpipe.c
	$(CC) -std=c99 -Wall -O2 -s -static -mconsole -o $@ $< -lkernel32

clean:
	rm -f gfpipe.exe
