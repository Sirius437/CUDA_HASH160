# GPU-Accelerated Hash Functions: RIPEMD160 & HASH160

High-performance CUDA implementations of RIPEMD160 and Bitcoin HASH160 (SHA2-256 → RIPEMD160) with Merkle-style optimizations.

## Performance Highlights

- **RIPEMD160**: 25.5 billion hashes/second
- **HASH160**: 1.05 billion operations/second
- **SHA2-256**: 16.4 billion hashes/second (via cuPQC)
- **Verified Correct**: All implementations validated against CPU reference

## What's Included

### Programs

1. **example_ripemd160** - Standalone RIPEMD160 benchmark
   - No external dependencies (except CUDA)
   - 25.5 billion hashes/second on RTX 5070
   - Merkle-style optimizations

2. **example_hash160** - Bitcoin HASH160 benchmark
   - Requires cuPQC library for SHA2-256
   - 1.05 billion HASH160 operations/second
   - Sequential SHA2 → RIPEMD160 pipeline

3. **example_hash160_optimized** - Pipelined HASH160
   - Double-buffered pipelining experiment
   - Shows that simple sequential is better for fast operations

4. **verify_gpu_hashes** - Verification program
   - Validates GPU implementations against CPU references
   - Tests SHA2-256, RIPEMD160, and HASH160
   - Requires CPU reference implementations

### Files

- `*.cu` - CUDA source files
- `ripemd160.cuh` - Proven RIPEMD160 implementation
- `sha256.h/cpp` - CPU SHA256 reference
- `ripemd160.h/cpp` - CPU RIPEMD160 reference
- `hash160.h/cpp` - CPU HASH160 reference
- `SHA2_BENCHMARK_RESULTS.md` - Complete performance analysis
- `Makefile` - Build system

## Requirements

- NVIDIA CUDA Toolkit (tested with CUDA 12+)
- cuPQC library (for SHA2-256 support)
- GPU with compute capability 5.0+
- C++17 compiler

## Building

### Quick Start

```bash
# Build all programs
make

# Build specific program
make example_ripemd160

# Build and run all tests
make test

# Clean build artifacts
make clean
```

### Configuration

Edit the Makefile to adjust cuPQC paths:

```makefile
CUPQC_INCLUDE_DIR=../../include/cupqc
CUPQC_COMMON_INCLUDE_DIR=../../include/
CUPQC_LIB_DIR=../../lib/
```

## Usage Examples

### RIPEMD160 Benchmark

```bash
./example_ripemd160
```

Output:
```
RIPEMD160 (33-byte compressed pubkey): 1e374ab924a652fa36b395d654d226bf901b6a04
Merkle-style: 25,462,079,287 hashes/sec
```

### HASH160 Benchmark

```bash
./example_hash160
```

Output:
```
HASH160 (SHA2-256 → RIPEMD160): c31b1d87d352c7f17bc1e24942b05bdd4c3387ea
Basic HASH160: 1,052,878,627 HASH160/sec
```

### Verification

```bash
./verify_gpu_hashes
```

Output:
```
✓ SHA2-256 VERIFICATION PASSED
✓ RIPEMD160 VERIFICATION PASSED
✓ HASH160 VERIFICATION PASSED
```

## Performance Details

See `SHA2_BENCHMARK_RESULTS.md` for complete performance analysis including:
- Optimization journey from 83M to 16.4B hashes/sec (SHA2)
- Merkle-style optimization techniques
- Comparison of different approaches
- Memory bandwidth analysis
- Bitcoin address generation use cases

## Key Optimizations

1. **Merkle-Style Thread Indexing**: Strided access pattern for full GPU utilization
2. **Shared Memory**: Reduced global memory bandwidth for input messages
3. **Optimal Block Configuration**: 256 threads/block, 768 blocks/grid
4. **Batch Processing**: Large batches to amortize kernel launch overhead
5. **Memory Coalescing**: Optimized access patterns for maximum bandwidth

## Applications

- **Bitcoin Address Generation**: 1.05 billion addresses/second
- **Blockchain Validation**: High-throughput transaction verification
- **Cryptographic Research**: Fast hash computation for analysis
- **Wallet Software**: Mass address generation
- **Security Testing**: Password cracking and hash analysis

## Architecture

### RIPEMD160 Implementation

Uses the proven compression function from `ripemd160.cuh`:
- Complete 80-round dual-line algorithm
- Correct constants and rotation amounts
- Little-endian byte ordering
- Verified against reference implementations

### HASH160 Pipeline

```
Input (33 bytes) → SHA2-256 → RIPEMD160 → Output (20 bytes)
                   ↓ (32 bytes)
```

Sequential processing with Merkle-style parallelism across multiple inputs.

## Verification

All GPU implementations are verified against trusted CPU reference implementations:
- SHA2-256: OpenSSL-compatible
- RIPEMD160: Reference implementation
- HASH160: Bitcoin-compatible

## License

MIT License - See individual files for details

## Credits

- RIPEMD160 implementation: Based on reference specification
- cuPQC library: NVIDIA cuPQC SDK
- Merkle optimizations: Adapted from cuPQC examples

## Hardware Tested

- NVIDIA GeForce RTX 5070
  - 48 SMs
  - CUDA Compute Capability 8.9
  - 615 GB/sec memory bandwidth

## Troubleshooting

### cuPQC Library Not Found

```bash
# Set library path
export LD_LIBRARY_PATH=/path/to/cupqc/lib:$LD_LIBRARY_PATH
```

### Compilation Errors

- Ensure CUDA Toolkit is installed
- Check cuPQC paths in Makefile
- Verify GPU compute capability compatibility

### Performance Issues

- Check GPU is not throttling (temperature/power)
- Ensure no other GPU workloads running
- Try different batch sizes in the code

## Contributing

Contributions welcome! Areas for improvement:
- Additional hash algorithms
- Further optimizations
- Support for more GPU architectures
- Extended verification tests

## References

- [RIPEMD-160 Specification](https://homes.esat.kuleuven.be/~bosselae/ripemd160.html)
- [Bitcoin Hash160](https://en.bitcoin.it/wiki/Technical_background_of_version_1_Bitcoin_addresses)
- [NVIDIA cuPQC SDK](https://developer.nvidia.com/cupqc)
- [CUDA Programming Guide](https://docs.nvidia.com/cuda/)
