SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
export V_C_ERROR_BUG_REPORT_DISABLED := 1

# Verified compiler baseline is pinned in .v-version and tools/v-commit.
# If bootstrapping a local compiler archive under .toolchain/v, verify its
# SHA-256 before extraction and remove .toolchain/v/AGENTS.md after unzipping.
V ?= $(or $(wildcard .toolchain/v/v),$(shell command -v v))
VLINT ?= $(shell command -v vlint)
DRIFT ?= $(shell command -v drift)
VERSION := $(shell sed -n "s/^[[:space:]]*version: '\(.*\)'[[:space:]]*$$/\1/p" v.mod)
EPOCH := $(shell git log -1 --format=%ct 2>/dev/null || date +%s)
OUT ?= .build/dist
BIN ?=
MODULE_DIRS := slots queue bitset hash tree cache text probability persistent spatial search
FMT_TARGETS := $(wildcard *.v) $(MODULE_DIRS) examples tools/bench
VMODULES_PATH := $(shell dirname '$(CURDIR)'):$(HOME)/.vmodules
VMOD_ROOT := $(CURDIR)/.build/vmodules
VMODULES_PATH := $(VMOD_ROOT):$(VMODULES_PATH)

COVERAGE_FILES := bitset/bitset.v cache/cache.v collections.v hash/hash.v \
	persistent/persistent.v probability/probability.v queue/queue.v search/search.v \
	slots/slots.v spatial/spatial.v text/text.v tree/art.v tree/tree.v

.PHONY: vmod-shim test coverage fmt vet bench lsan tsan lint check-imports check-docs ext-probe drift-check drift-gate bridge-provenance check package clean

vmod-shim:
	@mkdir -p '$(VMOD_ROOT)'
	@ln -sfn '$(CURDIR)' '$(VMOD_ROOT)/collections'

test: vmod-shim
	V='$(V)' VMODULES='$(VMODULES_PATH)' python3 tools/test.py

coverage: vmod-shim
	rm -rf -- .build/cover
	mkdir -p .build/cover
	V_C_ERROR_BUG_REPORT_DISABLED=1 VMODULES='$(VMODULES_PATH)' '$(V)' -coverage .build/cover test $(wildcard *_test.v) $(MODULE_DIRS)
	'$(V)' cover --json .build/cover/report.json .build/cover
	@expected=(); for file in $(COVERAGE_FILES); do \
		path=$$(realpath -e -- "$$file"); expected+=(--expect "$$path"); \
	done; python3 tools/check_v_coverage.py .build/cover/report.json --fail-under 65 "$${expected[@]}"

fmt:
	'$(V)' fmt -verify $(FMT_TARGETS)

vet: vmod-shim
	@mapfile -t v_files < <(find . -maxdepth 3 -name '*.v' ! -path './.build/*' ! -path './.vendor/*' ! -path './.toolchain/*' ! -path './tools/drift/*' | sed 's|^\./||' | sort); \
	for f in "$${v_files[@]}"; do \
		out=$$(VMODULES='$(VMODULES_PATH)' '$(V)' vet "$$f" 2>&1); \
		if [ -n "$$out" ]; then echo "$$out" >&2; exit 1; fi; \
	done

bench: vmod-shim
	@mkdir -p .build/bench
	VMODULES='$(VMODULES_PATH)' '$(V)' -W -prod -cflags '-ffp-contract=off -fno-lto' -gc none -o .build/bench/collections_bench tools/bench/collections_bench.v
	.build/bench/collections_bench

# Compile and run every module test binary AND public example directly under
# -gc none + ASan/LSan/UBSan to verify 0 leaks without instrumenting vtest.
lsan: vmod-shim
	@mkdir -p .build/lsan
	@mapfile -t test_files < <(find . -maxdepth 2 \( -name '*_test.v' \) ! -path './tools/*' ! -path './.build/*' ! -path './.vendor/*' | sed 's|^\./||' | sort); \
	if [ "$${#test_files[@]}" -eq 0 ]; then echo "no *_test.v files found" >&2; exit 1; fi; \
	for f in "$${test_files[@]}"; do \
		slug="$${f%.v}"; \
		slug="$${slug//\//_}"; \
		out=".build/lsan/$$slug"; \
		echo "[lsan] $$f"; \
		VMODULES='$(VMODULES_PATH)' '$(V)' -nocache -skip-running -gc none -cc gcc -cflags '-O0 -fsanitize=address,leak,undefined' -o "$$out" "$$f"; \
		ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=exitcode=23 \
		UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 "$$out"; \
	done
	@shopt -s nullglob; examples=(examples/*/main.v); \
	if [ "$${#examples[@]}" -eq 0 ]; then echo "no examples/*/main.v files found" >&2; exit 1; fi; \
	for f in "$${examples[@]}"; do \
		dir="$${f%/main.v}"; \
		out=".build/lsan/$${dir//\//_}"; \
		echo "[lsan] $$f"; \
		VMODULES='$(VMODULES_PATH)' '$(V)' -nocache -gc none -cc gcc -cflags '-O0 -fsanitize=address,leak,undefined' -o "$$out" "$$dir"; \
		ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=exitcode=23 \
		UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 "$$out" >/dev/null; \
	done

# Concurrent suites spawning threads (unit + law + concurrent store-ID tests).
# Disable ASLR for GCC TSan's shadow memory.
TSAN_TESTS := queue/queue_test.v queue/queue_laws_test.v cache/cache_test.v cache/cache_laws_test.v persistent/persistent_test.v persistent/persistent_laws_test.v slots/slots_test.v text/text_test.v

tsan: vmod-shim
	@mkdir -p .build/tsan
	@for f in $(TSAN_TESTS); do \
		slug="$${f%.v}"; \
		out=".build/tsan/$${slug//\//_}"; \
		echo "[tsan] $$f"; \
		VMODULES='$(VMODULES_PATH)' '$(V)' -nocache -skip-running -gc none -cc gcc -cflags '-O0 -fsanitize=thread' -o "$$out" "$$f"; \
		TSAN_OPTIONS=halt_on_error=1 setarch "$$(uname -m)" -R "$$out"; \
	done

# Verify external VMODULES consumer can import collections + all 11 submodules,
# compile AND execute cleanly under both default GC and -gc none + ASan/LSan/UBSan.
ext-probe: vmod-shim
	@tmp='$(CURDIR)/.build/ext-probe.'$$$$; mkdir "$$tmp"; \
	trap 'rm -rf "$$tmp"' EXIT; \
	printf 'module main\nimport base.errors\nimport base.context as bctx\nimport collections\nimport collections.slots\nimport collections.queue\nimport collections.bitset\nimport collections.hash\nimport collections.tree\nimport collections.cache\nimport collections.text\nimport collections.probability\nimport collections.persistent\nimport collections.spatial\nimport collections.search\nfn probe_narrow_bool(mut fv collections.FixedVec[int]) ! {\n\tok := fv.try_push(7)!\n\tassert ok\n}\nfn probe_s3_set(mut s3 cache.Cache[u64, int]) ! {\n\tok := s3.set(1, 10, 1, cache.no_expiry())!\n\tassert ok\n}\nfn probe() ! {\n\t_ = collections.version\n\tmut fv := collections.new_fixed_vec[int](4)!\n\tdefer { fv.destroy() }\n\tprobe_narrow_bool(mut fv)!\n\tmut sm := slots.new_slot_map[int](slots.SlotMapConfig{ capacity: 4, max_generation: 8, wrap_policy: .retire_slot, zero_on_remove: true })!\n\tdefer { sm.destroy() }\n\tmut r := queue.new_ring[int](4)!\n\tdefer { r.destroy() }\n\tmut bs := bitset.new_bit_set(64)!\n\tdefer { bs.destroy() }\n\tseed := hash.HashSeed{ k0: 1, k1: 2 }\n\tmut hm := hash.new_hash_map[u64, int](hash.HashMapConfig{ initial_cap: 8, max_cap: 64, max_load_num: 3, max_load_den: 4, seed: seed }, hash.hash_u64_key, hash.eq_u64)!\n\tdefer { hm.destroy() }\n\tmut hp := tree.new_heap[int](tree.HeapConfig{ initial_cap: 4, max_cap: 16 }, collections.compare_int)!\n\tdefer { hp.destroy() }\n\tmut c := cache.new_cache[u64, int](cache.CacheConfig{ max_entries: 4, max_weight: 64, admission: .always_admit, seed: seed, clock: bctx.system_monotonic_source() }, hash.hash_u64_key, hash.eq_u64)!\n\tdefer { c.destroy() }\n\tmut s3 := cache.new_cache[u64, int](cache.CacheConfig{ max_entries: 4, max_weight: 64, admission: .s3fifo, small_max_entries: 1, small_max_weight: 16, ghost_max_entries: 4, seed: seed, clock: bctx.system_monotonic_source() }, hash.hash_u64_key, hash.eq_u64)!\n\tdefer { s3.destroy() }\n\tprobe_s3_set(mut s3)!\n\tassert s3.get(1) or { -1 } == 10\n\tmut art := tree.new_art[int](tree.ArtConfig{ max_entries: 8, max_nodes: 8, max_key_bytes: 32 })!\n\tdefer { art.destroy() }\n\tart.insert("abc", 7)!\n\tassert art.get("abc") or { -1 } == 7\n\tmut a_out := []tree.ArtScanEntry[int]{len: 2}\n\tmut a_kb := []u8{len: 8}\n\tdefer { unsafe { a_out.free(); a_kb.free() } }\n\tassert art.prefix_scan_into("a", mut a_out, mut a_kb)! == 1\n\tmut ti := text.new_text_index("hi\\n")!\n\tdefer { ti.destroy() }\n\tmut bf := probability.new_bloom(probability.BloomConfig{ bit_count: 64, hash_count: 3, seed: seed })!\n\tdefer { bf.destroy() }\n\tmut pv := persistent.new_vector[int](persistent.PersistentVectorConfig{ max_entries: 16 })!\n\tdefer { pv.destroy() }\n\t_ = spatial.morton2(3, 5)\n\tmut arr := []int{cap: 3}\n\tarr << 1\n\tarr << 2\n\tarr << 3\n\tdefer { unsafe { arr.free() } }\n\tsv := search.new_sorted_view[int](arr, collections.compare_int)!\n\tassert sv.lower_bound(2) == 1\n\tmut dst_i := []int{len: 3}\n\tdefer { unsafe { dst_i.free() } }\n\tmut arr2 := []int{cap: 2}\n\tarr2 << 2\n\tarr2 << 3\n\tdefer { unsafe { arr2.free() } }\n\tsv2 := search.new_sorted_view[int](arr2, collections.compare_int)!\n\tassert sv.intersect_into(sv2, mut dst_i)! == 2\n\tmut rt := tree.new_radix_tree[int](tree.RadixConfig{ max_entries: 8, max_key_bytes: 32 })!\n\tdefer { rt.destroy() }\n\trt.insert("abc", 7)!\n\tmut rc := rt.cursor()!\n\tassert rc.step_prefix("abc")!.matched\n\tmut u64s := []u64{cap: 3}\n\tu64s << 10\n\tu64s << 30\n\tu64s << 20\n\tmut scr := []u64{len: 3}\n\tdefer { unsafe { u64s.free(); scr.free() } }\n\tcollections.radix_sort_u64_into(mut u64s, mut scr)!\n\tmut ef := search.new_elias_fano(u64s)!\n\tdefer { ef.destroy() }\n\tassert ef.at(1)! == 20\n\tmut fuse := probability.new_binary_fuse8(u64s, probability.BinaryFuseConfig{ seed: seed, max_build_retries: 16, duplicate_policy: .reject })!\n\tdefer { fuse.destroy() }\n\tassert fuse.maybe_contains(20)\n}\nfn main() {\n\tprobe() or {\n\t\terrors.destroy_error(err)\n\t\texit(1)\n\t}\n}\n' > "$$tmp/ext_probe.v"; \
	VMODULES='$(VMODULES_PATH)' '$(V)' -W -o "$$tmp/ext_gc" "$$tmp/ext_probe.v"; \
	"$$tmp/ext_gc"; \
	VMODULES='$(VMODULES_PATH)' '$(V)' -W -nocache -gc none -cc gcc -cflags '-O0 -fsanitize=address,leak,undefined' -o "$$tmp/ext_lsan" "$$tmp/ext_probe.v"; \
	ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=exitcode=23 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 "$$tmp/ext_lsan"

lint:
	@test -n '$(VLINT)' || { echo 'vlint not found in PATH' >&2; exit 2; }
	'$(VLINT)' check-config --config vlint.toml .
	'$(VLINT)' --config vlint.toml --fail-on-warn --check-suppressions .

check-imports:
	python3 tools/check_imports.py

check-docs: vmod-shim
	V='$(V)' VMODULES='$(VMODULES_PATH)' python3 tools/check_docs.py --check-snippets

drift-check:
	@test -n '$(DRIFT)' || { echo 'drift not found in PATH' >&2; exit 2; }
	'$(DRIFT)' check .drift

drift-gate: bridge-provenance vmod-shim
	@test -n '$(DRIFT)' || { echo 'drift not found in PATH' >&2; exit 2; }
	@rm -rf .build/events .build/mut-events .build/resolved
	@mkdir -p .build/resolved .build/events .build/mut-events
	'$(DRIFT)' show .drift/contracts --as json --out .build/resolved >/dev/null
	'$(DRIFT)' mutants .drift/contracts --out .build/mutants.json >/dev/null
	VJOBS=1 VMODULES='$(VMODULES_PATH):$(CURDIR)/tools/drift/bridges' DRIFT_CLI='$(DRIFT)' \
		DRIFT_RESOLVED=.build/resolved DRIFT_EVENTS=.build/events \
		DRIFT_MUTANTS=.build/mutants.json DRIFT_MUTATION_EVENTS=.build/mut-events \
		'$(V)' -W -gc none test tools/drift/tests
	'$(DRIFT)' gate .drift/contracts --events .build/events \
		--mutants .build/mutants.json --mutation-events .build/mut-events --explain

bridge-provenance:
	sha256sum -c --quiet tools/drift/bridges/drift_v/PROVENANCE.sha256

check: check-imports check-docs ext-probe fmt vet test lsan tsan lint drift-check drift-gate bridge-provenance

package:
	tools/package.sh collections '$(VERSION)' '$(EPOCH)' '$(OUT)' $(if $(BIN),'$(BIN)')

clean:
	rm -rf .build dist
