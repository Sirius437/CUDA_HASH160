NVCC=nvcc
NVCC_FLAGS=-dlto -arch=native -std=c++17 -O3

# cuPQC paths (adjust these for your installation)
CUPQC_INCLUDE_DIR=include/cupqc
CUPQC_COMMON_INCLUDE_DIR=include/
CUPQC_LIB_DIR=lib/

# Source files
SRCS = example_ripemd160.cu example_hash160.cu example_hash160_optimized.cu verify_gpu_hashes.cu
TARGETS = $(patsubst %.cu,%,$(SRCS))

# CPU reference implementation files
CPU_REFS = sha256.cpp ripemd160.cpp hash160.cpp

.PHONY: all clean test

all: $(TARGETS)

# example_ripemd160 - standalone RIPEMD160 benchmark (no cuPQC needed)
example_ripemd160: example_ripemd160.cu ripemd160.cuh
	$(NVCC) $(NVCC_FLAGS) -o $@ $<

# example_hash160 - HASH160 benchmark (needs cuPQC for SHA2)
example_hash160: example_hash160.cu ripemd160.cuh
	$(NVCC) $(NVCC_FLAGS) -L$(CUPQC_LIB_DIR) -lcupqc-hash -o $@ $< -I$(CUPQC_COMMON_INCLUDE_DIR) -I$(CUPQC_INCLUDE_DIR)

# example_hash160_optimized - Pipelined HASH160 (needs cuPQC for SHA2)
example_hash160_optimized: example_hash160_optimized.cu ripemd160.cuh
	$(NVCC) $(NVCC_FLAGS) -L$(CUPQC_LIB_DIR) -lcupqc-hash -o $@ $< -I$(CUPQC_COMMON_INCLUDE_DIR) -I$(CUPQC_INCLUDE_DIR)

# verify_gpu_hashes - Verification program (needs cuPQC and CPU references)
verify_gpu_hashes: verify_gpu_hashes.cu ripemd160.cuh $(CPU_REFS)
	$(NVCC) $(NVCC_FLAGS) -L$(CUPQC_LIB_DIR) -lcupqc-hash -o $@ verify_gpu_hashes.cu $(CPU_REFS) -I$(CUPQC_COMMON_INCLUDE_DIR) -I$(CUPQC_INCLUDE_DIR)

# Test target - run all programs
test: all
	@echo "=== Testing RIPEMD160 ==="
	./example_ripemd160
	@echo ""
	@echo "=== Testing HASH160 ==="
	./example_hash160
	@echo ""
	@echo "=== Testing HASH160 Optimized ==="
	./example_hash160_optimized
	@echo ""
	@echo "=== Verifying GPU Implementations ==="
	./verify_gpu_hashes

clean:
	rm -f $(TARGETS)

# Help target
help:
	@echo "Available targets:"
	@echo "  all                        - Build all programs"
	@echo "  example_ripemd160          - Build RIPEMD160 benchmark (standalone)"
	@echo "  example_hash160            - Build HASH160 benchmark"
	@echo "  example_hash160_optimized  - Build pipelined HASH160"
	@echo "  verify_gpu_hashes          - Build verification program"
	@echo "  test                       - Build and run all programs"
	@echo "  clean                      - Remove all built programs"
	@echo ""
	@echo "Requirements:"
	@echo "  - NVIDIA CUDA Toolkit"
	@echo "  - cuPQC library (for SHA2 support)"
	@echo "  - GPU with compute capability 5.0+"

.DEFAULT_GOAL := all
