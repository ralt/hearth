.PHONY: all
all: bin/website
bin/website: main.c
	mkdir -p bin
	$(CC) -O2 -Wall -Wextra -Werror -o $@ $< $$(pkg-config --cflags --libs openssl)
