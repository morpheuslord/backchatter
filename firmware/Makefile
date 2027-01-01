# Host-side builds: the simulator and the tests. The firmware itself is built by
# tools/build.sh. Needs cJSON from an ESP-IDF checkout.
IDF_PATH ?= $(error Set IDF_PATH to your ESP-IDF checkout)
CJSON = $(IDF_PATH)/components/json/cJSON
CORE = components/bc_core/bc_frame.c components/bc_core/bc_air.c components/bc_ctl/bc_ctl.c
INC = -Icomponents/bc_core/include -Icomponents/bc_ctl/include -isystem $(CJSON)
FLAGS = -std=gnu17 -g -O1 -Wall -Wextra -Wno-unused-parameter -Werror -fsanitize=address,undefined -fno-sanitize-recover=all

.PHONY: test sim clean
sim: out/bcsim
test: out/test_core out/bcsim
	./out/test_core
	python3 -I tests/test_link.py out/bcsim

out/bcsim: sim/bcsim.c $(CORE) $(wildcard components/*/include/*.h)
	@mkdir -p out
	$(CC) $(FLAGS) $(INC) -o $@ sim/bcsim.c $(CORE) $(CJSON)/cJSON.c -lutil -lm
out/test_core: tests/test_core.c $(CORE) $(wildcard components/*/include/*.h)
	@mkdir -p out
	$(CC) $(FLAGS) $(INC) -o $@ tests/test_core.c $(CORE) $(CJSON)/cJSON.c -lm
clean:
	rm -rf out
