#include <vector>
#include <iomanip>
#include <hash.hpp>
#include <stdio.h>
#include <chrono>
#include <cstring>
#include "ripemd160.cuh"

using namespace cupqc;

// Wrapper class for RIPEMD160 using proven ripemd160.cuh implementation
class RIPEMD160_WRAPPER {
private:
    uint32_t state[5];
    uint8_t buffer[64];
    size_t buflen;
    uint64_t total_len;
    
public:
    static constexpr size_t digest_size = 20;
    
    __device__ RIPEMD160_WRAPPER() {
        reset();
    }
    
    __device__ void reset() {
        state[0] = 0x67452301;
        state[1] = 0xEFCDAB89;
        state[2] = 0x98BADCFE;
        state[3] = 0x10325476;
        state[4] = 0xC3D2E1F0;
        buflen = 0;
        total_len = 0;
        for (int i = 0; i < 64; i++) buffer[i] = 0;
    }
    
    __device__ void update(const uint8_t* data, size_t len) {
        total_len += len;
        
        for (size_t i = 0; i < len; i++) {
            buffer[buflen++] = data[i];
            
            if (buflen == 64) {
                uint32_t X[16];
                for (int j = 0; j < 16; j++) {
                    X[j] = ((uint32_t)buffer[j*4+3] << 24) |
                           ((uint32_t)buffer[j*4+2] << 16) |
                           ((uint32_t)buffer[j*4+1] << 8) |
                           ((uint32_t)buffer[j*4]);
                }
                cuda_compress_from_X(state, X);
                buflen = 0;
            }
        }
    }
    
    __device__ void finalize() {
        buffer[buflen++] = 0x80;
        
        if (buflen > 56) {
            while (buflen < 64) buffer[buflen++] = 0;
            uint32_t X[16];
            for (int j = 0; j < 16; j++) {
                X[j] = ((uint32_t)buffer[j*4+3] << 24) |
                       ((uint32_t)buffer[j*4+2] << 16) |
                       ((uint32_t)buffer[j*4+1] << 8) |
                       ((uint32_t)buffer[j*4]);
            }
            cuda_compress_from_X(state, X);
            buflen = 0;
        }
        
        while (buflen < 56) buffer[buflen++] = 0;
        
        uint64_t bit_len = total_len * 8;
        for (int i = 0; i < 8; i++) {
            buffer[56 + i] = (bit_len >> (8 * i)) & 0xFF;
        }
        
        uint32_t X[16];
        for (int j = 0; j < 16; j++) {
            X[j] = ((uint32_t)buffer[j*4+3] << 24) |
                   ((uint32_t)buffer[j*4+2] << 16) |
                   ((uint32_t)buffer[j*4+1] << 8) |
                   ((uint32_t)buffer[j*4]);
        }
        cuda_compress_from_X(state, X);
    }
    
    __device__ void digest(uint8_t* out, size_t out_len) {
        for (size_t i = 0; i < out_len && i < 20; i++) {
            out[i] = (state[i/4] >> (8 * (i % 4))) & 0xFF;
        }
    }
};

using SHA2_256_THREAD = decltype(SHA2_256() + Thread());
using RIPEMD160_THREAD = RIPEMD160_WRAPPER;

// HASH160 kernel: SHA2-256 → RIPEMD160
__global__ void hash160_kernel(uint8_t* hash160_digests, const uint8_t* msg, size_t inbuf_len, uint64_t num_hashes)
{
    // Use shared memory for the input message
    __shared__ uint8_t shared_msg[64];
    
    if (threadIdx.x == 0) {
        size_t copy_len = min(inbuf_len, 64UL);
        for (size_t i = 0; i < copy_len; i++) {
            shared_msg[i] = msg[i];
        }
    }
    __syncthreads();
    
    // Merkle-style strided indexing
    uint64_t global_thread_idx = threadIdx.x + blockIdx.x * blockDim.x;
    
    if (global_thread_idx < num_hashes) {
        // Step 1: Compute SHA2-256
        SHA2_256_THREAD sha2_hash {};
        uint8_t sha2_digest[SHA2_256_THREAD::digest_size];
        
        sha2_hash.reset();
        sha2_hash.update(shared_msg, inbuf_len);
        sha2_hash.finalize();
        sha2_hash.digest(sha2_digest, SHA2_256_THREAD::digest_size);
        
        // Step 2: Compute RIPEMD160 of SHA2-256 digest
        RIPEMD160_THREAD ripemd160_hash {};
        uint8_t* current_hash160 = hash160_digests + global_thread_idx * RIPEMD160_THREAD::digest_size;
        
        ripemd160_hash.reset();
        ripemd160_hash.update(sha2_digest, SHA2_256_THREAD::digest_size);
        ripemd160_hash.finalize();
        ripemd160_hash.digest(current_hash160, RIPEMD160_THREAD::digest_size);
    }
}

// Optimized HASH160 kernel with shared SHA2 digests
__global__ void hash160_optimized_kernel(uint8_t* hash160_digests, const uint8_t* msg, size_t inbuf_len, uint64_t num_hashes)
{
    // Use shared memory for both input message and SHA2 digests
    __shared__ uint8_t shared_msg[64];
    __shared__ uint8_t shared_sha2_digests[256 * SHA2_256_THREAD::digest_size]; // 256 SHA2 digests
    
    if (threadIdx.x == 0) {
        size_t copy_len = min(inbuf_len, 64UL);
        for (size_t i = 0; i < copy_len; i++) {
            shared_msg[i] = msg[i];
        }
    }
    __syncthreads();
    
    // Step 1: Compute SHA2-256 digests in parallel
    SHA2_256_THREAD sha2_hash {};
    uint8_t* my_sha2_digest = shared_sha2_digests + threadIdx.x * SHA2_256_THREAD::digest_size;
    
    sha2_hash.reset();
    sha2_hash.update(shared_msg, inbuf_len);
    sha2_hash.finalize();
    sha2_hash.digest(my_sha2_digest, SHA2_256_THREAD::digest_size);
    
    __syncthreads();
    
    // Step 2: Compute RIPEMD160 of SHA2-256 digests
    uint64_t global_thread_idx = threadIdx.x + blockIdx.x * blockDim.x;
    
    if (global_thread_idx < num_hashes) {
        RIPEMD160_THREAD ripemd160_hash {};
        uint8_t* current_hash160 = hash160_digests + global_thread_idx * RIPEMD160_THREAD::digest_size;
        
        ripemd160_hash.reset();
        ripemd160_hash.update(my_sha2_digest, SHA2_256_THREAD::digest_size);
        ripemd160_hash.finalize();
        ripemd160_hash.digest(current_hash160, RIPEMD160_THREAD::digest_size);
    }
}

void hash160(std::vector<uint8_t>& digest, std::vector<uint8_t>& msg)
{
    uint8_t* d_msg;
    uint8_t* d_digest;
    cudaMalloc(reinterpret_cast<void**>(&d_msg), msg.size());
    cudaMalloc(reinterpret_cast<void**>(&d_digest), digest.size());

    cudaMemcpy(d_msg, msg.data(), msg.size(), cudaMemcpyHostToDevice);

    hash160_kernel<<<1, 32>>>(d_digest, d_msg, msg.size(), 1);

    cudaMemcpy(digest.data(), d_digest, digest.size(), cudaMemcpyDeviceToHost);

    cudaFree(d_msg);
    cudaFree(d_digest);
}

void benchmark_hash160_throughput(std::vector<uint8_t>& msg, double duration_seconds = 10.0)
{
    const size_t msg_size = msg.size();
    const size_t hash160_digest_size = RIPEMD160_THREAD::digest_size;
    
    // Determine optimal grid/block configuration
    int device;
    cudaGetDevice(&device);
    cudaDeviceProp prop;
    cudaGetDeviceProperties(&prop, device);
    
    // Optimize for RTX 5070 using Merkle-style configuration
    const int threads_per_block = 256;
    const int max_blocks_per_sm = 16;
    const int total_blocks = prop.multiProcessorCount * max_blocks_per_sm;
    const uint64_t batch_size = total_blocks * threads_per_block;
    
    std::vector<uint8_t> digest(batch_size * hash160_digest_size, 0);
    
    // Allocate device memory
    uint8_t* d_msg;
    uint8_t* d_digests;
    cudaMalloc(reinterpret_cast<void**>(&d_msg), msg_size);
    cudaMalloc(reinterpret_cast<void**>(&d_digests), batch_size * hash160_digest_size);
    cudaMemcpy(d_msg, msg.data(), msg_size, cudaMemcpyHostToDevice);
    
    printf("Running HASH160 (SHA2-256 → RIPEMD160) benchmark for %.1f seconds...\n", duration_seconds);
    printf("Message size: %zu bytes (secp256k1 compressed pubkey)\n", msg_size);
    printf("Batch size: %lu parallel HASH160 operations\n", batch_size);
    printf("GPU: %s, SMs: %d, Threads/block: %d, Blocks/grid: %d\n", 
           prop.name, prop.multiProcessorCount, threads_per_block, total_blocks);
    printf("Optimization: Merkle-style strided indexing + shared SHA2 digests\n");
    
    // Test both kernels
    printf("\n--- Testing Basic HASH160 kernel ---\n");
    
    // Warm up basic kernel
    for (int i = 0; i < 5; i++) {
        hash160_kernel<<<total_blocks, threads_per_block>>>(d_digests, d_msg, msg_size, batch_size);
    }
    cudaDeviceSynchronize();
    
    // Benchmark basic kernel
    auto start_time = std::chrono::high_resolution_clock::now();
    auto end_time = start_time + std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::duration<double>(duration_seconds));
    
    uint64_t hash_count = 0;
    while (std::chrono::high_resolution_clock::now() < end_time) {
        hash160_kernel<<<total_blocks, threads_per_block>>>(d_digests, d_msg, msg_size, batch_size);
        hash_count += batch_size;
    }
    cudaDeviceSynchronize();
    
    auto actual_end = std::chrono::high_resolution_clock::now();
    auto actual_duration = std::chrono::duration_cast<std::chrono::microseconds>(actual_end - start_time);
    double actual_seconds = actual_duration.count() / 1000000.0;
    
    double hash160_per_second = hash_count / actual_seconds;
    double mb_per_second = (hash_count * msg_size) / (actual_seconds * 1024 * 1024);
    
    printf("Basic HASH160: %.3f seconds, %lu operations, %.2f HASH160/sec, %.2f MB/sec\n", 
           actual_seconds, hash_count, hash160_per_second, mb_per_second);
    
    printf("\n--- Testing Optimized HASH160 kernel (shared SHA2) ---\n");
    
    // Warm up optimized kernel
    for (int i = 0; i < 5; i++) {
        hash160_optimized_kernel<<<total_blocks, threads_per_block>>>(d_digests, d_msg, msg_size, batch_size);
    }
    cudaDeviceSynchronize();
    
    // Benchmark optimized kernel
    start_time = std::chrono::high_resolution_clock::now();
    end_time = start_time + std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::duration<double>(duration_seconds));
    
    hash_count = 0;
    while (std::chrono::high_resolution_clock::now() < end_time) {
        hash160_optimized_kernel<<<total_blocks, threads_per_block>>>(d_digests, d_msg, msg_size, batch_size);
        hash_count += batch_size;
    }
    cudaDeviceSynchronize();
    
    actual_end = std::chrono::high_resolution_clock::now();
    actual_duration = std::chrono::duration_cast<std::chrono::microseconds>(actual_end - start_time);
    actual_seconds = actual_duration.count() / 1000000.0;
    
    hash160_per_second = hash_count / actual_seconds;
    mb_per_second = (hash_count * msg_size) / (actual_seconds * 1024 * 1024);
    
    printf("Optimized HASH160: %.3f seconds, %lu operations, %.2f HASH160/sec, %.2f MB/sec\n", 
           actual_seconds, hash_count, hash160_per_second, mb_per_second);
    
    cudaFree(d_msg);
    cudaFree(d_digests);
}

int main([[maybe_unused]] int argc, [[maybe_unused]] char* argv[]) {
    // Use secp256k1 compressed public key size (33 bytes)
    const size_t key_size = 33;
    std::vector<uint8_t> msg(key_size);
    
    // Fill with sample data (simulating a compressed public key)
    for (size_t i = 0; i < key_size; i++) {
        msg[i] = static_cast<uint8_t>(i);
    }
    
    std::vector<uint8_t> digest(RIPEMD160_THREAD::digest_size, 0);
    
    // Original functionality
    hash160(digest, msg);
    printf("HASH160 (SHA2-256 → RIPEMD160) of 33-byte compressed pubkey: ");
    for (uint8_t num : digest) {
        printf("%02x", num);
    }
    printf("\n\n");
    
    // Run throughput benchmark
    benchmark_hash160_throughput(msg, 10.0);
    
    return 0;
}
