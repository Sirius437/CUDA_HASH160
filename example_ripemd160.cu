#include <vector>
#include <iomanip>
#include <stdio.h>
#include <chrono>
#include <cstring>
#include "ripemd160.cuh"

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
                // Process block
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
        // Padding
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
        
        // Append length in bits (little-endian)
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

using RIPEMD160_THREAD = RIPEMD160_WRAPPER;

// Original inefficient kernel (for comparison)
__global__ void hash_ripemd160_kernel(uint8_t* digest, const uint8_t* msg, size_t inbuf_len)
{
    RIPEMD160_THREAD hash {};
    // Only thread 0 performs the hash computation for this single message
    if (threadIdx.x == 0) {
        hash.reset();
        hash.update(msg, inbuf_len);
        hash.finalize();
        hash.digest(digest, RIPEMD160_THREAD::digest_size);
    }
}

// Merkle-style optimized kernel for RIPEMD160
__global__ void hash_ripemd160_merkle_style_kernel(uint8_t* digests, const uint8_t* msg, size_t inbuf_len, uint64_t num_hashes)
{
    // Use shared memory to reduce global memory access for the message
    __shared__ uint8_t shared_msg[64]; // Shared buffer for message (up to 64 bytes)
    
    // Copy message to shared memory (only first thread needs to do this)
    if (threadIdx.x == 0) {
        size_t copy_len = min(inbuf_len, 64UL);
        for (size_t i = 0; i < copy_len; i++) {
            shared_msg[i] = msg[i];
        }
    }
    __syncthreads();
    
    // Merkle-style strided indexing across entire grid
    uint64_t global_thread_idx = threadIdx.x + blockIdx.x * blockDim.x;
    
    // Each thread processes one hash with proper bounds checking
    if (global_thread_idx < num_hashes) {
        RIPEMD160_THREAD hash {};
        uint8_t* current_digest = digests + global_thread_idx * RIPEMD160_THREAD::digest_size;
        
        hash.reset();
        hash.update(shared_msg, inbuf_len);
        hash.finalize();
        hash.digest(current_digest, RIPEMD160_THREAD::digest_size);
    }
}

// Batch processing kernel for maximum throughput
__global__ void hash_ripemd160_batch_kernel(uint8_t* digests, const uint8_t* msg, size_t inbuf_len, uint64_t num_hashes, uint64_t batch_size)
{
    // Use shared memory to reduce global memory access for the message
    __shared__ uint8_t shared_msg[64]; // Shared buffer for message (up to 64 bytes)
    
    // Copy message to shared memory (only first thread needs to do this)
    if (threadIdx.x == 0) {
        size_t copy_len = min(inbuf_len, 64UL);
        for (size_t i = 0; i < copy_len; i++) {
            shared_msg[i] = msg[i];
        }
    }
    __syncthreads();
    
    // Each thread processes multiple hashes in a batch (similar to Merkle sub-tree approach)
    uint64_t global_thread_idx = threadIdx.x + blockIdx.x * blockDim.x;
    uint64_t hashes_per_thread = (batch_size + gridDim.x * blockDim.x - 1) / (gridDim.x * blockDim.x);
    uint64_t start_hash = global_thread_idx * hashes_per_thread;
    uint64_t end_hash = min(start_hash + hashes_per_thread, num_hashes);
    
    for (uint64_t hash_idx = start_hash; hash_idx < end_hash; hash_idx++) {
        RIPEMD160_THREAD hash {};
        uint8_t* current_digest = digests + hash_idx * RIPEMD160_THREAD::digest_size;
        
        hash.reset();
        hash.update(shared_msg, inbuf_len);
        hash.finalize();
        hash.digest(current_digest, RIPEMD160_THREAD::digest_size);
    }
}

void hash_ripemd160(std::vector<uint8_t>& digest, std::vector<uint8_t>& msg)
{
    uint8_t* d_msg;
    uint8_t* d_digest;
    cudaMalloc(reinterpret_cast<void**>(&d_msg), msg.size());
    cudaMalloc(reinterpret_cast<void**>(&d_digest), digest.size());

    cudaMemcpy(d_msg, msg.data(), msg.size(), cudaMemcpyHostToDevice);

    hash_ripemd160_kernel<<<1, 32>>>(d_digest, d_msg, msg.size());

    cudaMemcpy(digest.data(), d_digest, digest.size(), cudaMemcpyDeviceToHost);

    cudaFree(d_msg);
    cudaFree(d_digest);
}

void benchmark_ripemd160_throughput(std::vector<uint8_t>& msg, double duration_seconds = 10.0)
{
    const size_t msg_size = msg.size();
    const size_t digest_size = RIPEMD160_THREAD::digest_size;
    
    // Determine optimal grid/block configuration (Merkle-style)
    int device;
    cudaGetDevice(&device);
    cudaDeviceProp prop;
    cudaGetDeviceProperties(&prop, device);
    
    // Optimize for RTX 5070 using Merkle-style configuration
    const int threads_per_block = 256; // Optimal for most GPUs
    const int max_blocks_per_sm = 16;  // Conservative estimate
    const int total_blocks = prop.multiProcessorCount * max_blocks_per_sm;
    const uint64_t batch_size = total_blocks * threads_per_block * 16; // Each thread processes 16 hashes
    
    std::vector<uint8_t> digest(batch_size * digest_size, 0);
    
    // Allocate device memory for batch processing
    uint8_t* d_msg;
    uint8_t* d_digests;
    cudaMalloc(reinterpret_cast<void**>(&d_msg), msg_size);
    cudaMalloc(reinterpret_cast<void**>(&d_digests), batch_size * digest_size);
    cudaMemcpy(d_msg, msg.data(), msg_size, cudaMemcpyHostToDevice);
    
    printf("Running RIPEMD160 Merkle-optimized benchmark for %.1f seconds...\n", duration_seconds);
    printf("Message size: %zu bytes (secp256k1 compressed pubkey)\n", msg_size);
    printf("Batch size: %lu parallel hashes\n", batch_size);
    printf("GPU: %s, SMs: %d, Threads/block: %d, Blocks/grid: %d\n", 
           prop.name, prop.multiProcessorCount, threads_per_block, total_blocks);
    printf("Optimization: Merkle-style strided indexing + batch processing\n");
    
    // Test both kernels for comparison
    printf("\n--- Testing Merkle-style kernel (1 hash/thread) ---\n");
    
    // Warm up Merkle-style kernel
    for (int i = 0; i < 5; i++) {
        hash_ripemd160_merkle_style_kernel<<<total_blocks, threads_per_block>>>(d_digests, d_msg, msg_size, batch_size);
    }
    cudaDeviceSynchronize();
    
    // Benchmark Merkle-style kernel
    auto start_time = std::chrono::high_resolution_clock::now();
    auto end_time = start_time + std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::duration<double>(duration_seconds));
    
    uint64_t hash_count = 0;
    while (std::chrono::high_resolution_clock::now() < end_time) {
        hash_ripemd160_merkle_style_kernel<<<total_blocks, threads_per_block>>>(d_digests, d_msg, msg_size, batch_size);
        hash_count += batch_size;
    }
    cudaDeviceSynchronize();
    
    auto actual_end = std::chrono::high_resolution_clock::now();
    auto actual_duration = std::chrono::duration_cast<std::chrono::microseconds>(actual_end - start_time);
    double actual_seconds = actual_duration.count() / 1000000.0;
    
    double hashes_per_second = hash_count / actual_seconds;
    double mb_per_second = (hash_count * msg_size) / (actual_seconds * 1024 * 1024);
    
    printf("Merkle-style: %.3f seconds, %lu hashes, %.2f hashes/sec, %.2f MB/sec\n", 
           actual_seconds, hash_count, hashes_per_second, mb_per_second);
    
    printf("\n--- Testing Batch kernel (16 hashes/thread) ---\n");
    
    // Warm up batch kernel
    for (int i = 0; i < 5; i++) {
        hash_ripemd160_batch_kernel<<<total_blocks, threads_per_block>>>(d_digests, d_msg, msg_size, batch_size, batch_size);
    }
    cudaDeviceSynchronize();
    
    // Benchmark batch kernel
    start_time = std::chrono::high_resolution_clock::now();
    end_time = start_time + std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::duration<double>(duration_seconds));
    
    hash_count = 0;
    while (std::chrono::high_resolution_clock::now() < end_time) {
        hash_ripemd160_batch_kernel<<<total_blocks, threads_per_block>>>(d_digests, d_msg, msg_size, batch_size, batch_size);
        hash_count += batch_size;
    }
    cudaDeviceSynchronize();
    
    actual_end = std::chrono::high_resolution_clock::now();
    actual_duration = std::chrono::duration_cast<std::chrono::microseconds>(actual_end - start_time);
    actual_seconds = actual_duration.count() / 1000000.0;
    
    hashes_per_second = hash_count / actual_seconds;
    mb_per_second = (hash_count * msg_size) / (actual_seconds * 1024 * 1024);
    
    printf("Batch kernel: %.3f seconds, %lu hashes, %.2f hashes/sec, %.2f MB/sec\n", 
           actual_seconds, hash_count, hashes_per_second, mb_per_second);
    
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
    hash_ripemd160(digest, msg);
    printf("RIPEMD160 (33-byte compressed pubkey): ");
    for (uint8_t num : digest) {
        printf("%02x", num);
    }
    printf("\n\n");
    
    // Run throughput benchmark
    benchmark_ripemd160_throughput(msg, 10.0);
    
    return 0;
}
