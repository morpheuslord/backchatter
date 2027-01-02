# Host-side builds: the simulator and the tests. The firmware itself is built by
# tools/build.sh. Needs cJSON from an ESP-IDF checkout.
IDF_PATH ?= $(error Set IDF_PATH to your ESP-IDF checkout)
CJSON = $(IDF_PATH)/components/json/cJSON
CORE = components/bc_core/bc_frame.c components/bc_core/bc_air.c components/bc_ctl/bc_ctl.c components/bc_rfid/bc_rfid.c components/bc_sdr/bc_sdr.c components/bc_ui/bc_ui.c
FAKES = sim/fake_rc522.c
INC = -Icomponents/bc_core/include -Icomponents/bc_ctl/include -Icomponents/bc_rfid/include -Icomponents/bc_sdr/include -Icomponents/bc_ui/include -Isim -isystem $(CJSON)
FLAGS = -std=gnu17 -g -O1 -Wall -Wextra -Wno-unused-parameter -Werror -fsanitize=address,undefined -fno-sanitize-recover=all

.PHONY: test sim clean
sim: out/bcsim
test: out/test_core out/test_rfid out/test_ui out/bcsim
	./out/test_core
	./out/test_rfid
	./out/test_ui
	python3 -I tests/test_pack.py
	python3 -I tests/test_link.py out/bcsim

out/bcsim: sim/bcsim.c $(FAKES) $(CORE) $(wildcard components/*/include/*.h)
	@mkdir -p out
	$(CC) $(FLAGS) $(INC) -o $@ sim/bcsim.c $(FAKES) $(CORE) $(CJSON)/cJSON.c -lutil -lm -lpthread
out/test_core: tests/test_core.c $(CORE) $(wildcard components/*/include/*.h)
	@mkdir -p out
	$(CC) $(FLAGS) $(INC) -o $@ tests/test_core.c $(CORE) $(CJSON)/cJSON.c -lm
out/test_ui: tests/test_ui.c $(CORE) $(wildcard components/*/include/*.h)
	@mkdir -p out
	$(CC) $(FLAGS) $(INC) -o $@ tests/test_ui.c $(CORE) $(CJSON)/cJSON.c -lm
out/test_rfid: tests/test_rfid.c $(FAKES) components/bc_rfid/bc_rfid.c $(wildcard components/*/include/*.h sim/*.h)
	@mkdir -p out
	$(CC) $(FLAGS) $(INC) -o $@ tests/test_rfid.c $(FAKES) components/bc_rfid/bc_rfid.c
clean:
	rm -rf out
