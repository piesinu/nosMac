CC = /opt/homebrew/bin/i686-w64-mingw32-gcc
WINDRES = /opt/homebrew/bin/i686-w64-mingw32-windres
CFLAGS = -std=c99 -Wall -O2 -s -shared -static-libgcc
libcef.dll: cefshim.c libcef.def version.o
	$(CC) $(CFLAGS) -o $@ cefshim.c version.o libcef.def
version.o: version.rc
	$(WINDRES) -O coff -o $@ $<
clean:
	rm -f libcef.dll version.o
