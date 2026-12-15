.PHONY: all test install uninstall enable-sleep disable-sleep

all: panel input

panel: panel.c lid.h
	clang -O2 -Wall -Wextra $< -framework IOKit -framework CoreFoundation -o $@

input: input.m lid.h
	clang -O2 -Wall -Wextra $< -framework IOKit -framework Foundation -framework CoreFoundation -o $@

cycle: cycle.m lid.h
	clang -fobjc-arc -O2 -Wall -Wextra $< -framework IOKit -framework Foundation -framework CoreFoundation -o $@

test: all cycle
	./panel test
	./input test
	./cycle test
	sh -n services.sh
	sh -n sleep-test
	plutil -lint local.lidguard.*.plist

install: test
	sh services.sh install

enable-sleep: test
	sh services.sh enable-sleep

disable-sleep:
	sh services.sh disable-sleep

uninstall:
	sh services.sh uninstall
