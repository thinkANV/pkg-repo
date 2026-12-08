# Build, verify and test the package repository.
#
#   make            # repack every package and regenerate index, then verify
#   make verify     # check index against the containers, no rebuild
#   make e2e        # boot a ThinkANV image and install from here (needs one)
#   make clean      # remove the containers and index (rebuild with make)

THINKANV ?= ../thinkANV

.PHONY: all repo verify e2e clean

all: repo

repo:
	bash tools/build-repo.sh

verify:
	python3 tools/verify.py

e2e:
	THINKANV="$(THINKANV)" bash tools/e2e.sh

clean:
	rm -f -- *.apv index .e2e-*
