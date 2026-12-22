.PHONY: test check

test:
	bash tests/verify_pg.sh

check: test
