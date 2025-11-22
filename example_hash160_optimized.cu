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

// Step 1: SHA2-256 kernel - processes large batches
__global__ void sha2_batch_kernel(uint8_t* sha2_digests, const uint8_t* msg, size_t inbuf_len, uint64_t num_hashes)
{
    __shared__ uint8_t shared_msg[64];
    
    if (threadIdx.x == 0) {
        size_t copy_len = min(inbuf_len, 64UL);
        for (size_t i = 0; i < copy_len; i++) {
            shared_msg[i] = msg[i];
        }
    }
    __syncthreads();
    
    uint64_t global_thread_idx = threadIdx.x + blockIdx.x * blockDim.x;
    
    if (global_thread_idx < num_hashes) {
        SHA2_256_THREAD sha2_hash {};
        uint8_t* current_sha2 = sha2_digests + global_thread_idx * SHA2_256_THREAD::digest_size;
        
        sha2_hash.reset();
        sha2_hash.update(shared_msg, inbuf_len);
        sha2_hash.finalize();
        sha2_hash.digest(current_sha2, SHA2_256_THREAD::digest_size);
    }
}

// Step 2: RIPEMD160 kernel - processes SHA2 digests in batches
__global__ void ripemd160_batch_kernel(uint8_t* hash160_digests, const uint8_t* sha2_digests, uint64_t num_hashes)
{
    __shared__ uint8_t shared_sha2_batch[256 * SHA2_256_THREAD::digest_size]; // 256 SHA2 digests in shared memory
    
    // Load SHA2 digests into shared memory
    uint64_t global_thread_idx = threadIdx.x + blockIdx.x * blockDim.x;
    
    if (global_thread_idx < num_hashes) {
        const uint8_t* src_sha2 = sha2_digests + global_thread_idx * SHA2_256_THREAD::digest_size;
        uint8_t* dst_sha2 = shared_sha2_batch + threadIdx.x * SHA2_256_THREAD::digest_size;
        
        #pragma unroll
        for (int i = 0; i < SHA2_256_THREAD::digest_size; i++) {
            dst_sha2[i] = src_sha2[i];
        }
    }
    __syncthreads();
    
    // Compute RIPEMD160 of SHA2 digests
    if (global_thread_idx < num_hashes) {
        RIPEMD160_THREAD ripemd160_hash {};
        uint8_t* current_hash160 = hash160_digests + global_thread_idx * RIPEMD160_THREAD::digest_size;
        uint8_t* my_sha2 = shared_sha2_batch + threadIdx.x * SHA2_256_THREAD::digest_size;
        
        ripemd160_hash.reset();
        ripemd160_hash.update(my_sha2, SHA2_256_THREAD::digest_size);
        ripemd160_hash.finalize();
        ripemd160_hash.digest(current_hash160, RIPEMD160_THREAD::digest_size);
    }
}

// Pipelined HASH160 - processes multiple batches concurrently
void benchmark_hash160_pipelined(std::vector<uint8_t>& msg, double duration_seconds = 10.0)
{
    const size_t msg_size = msg.size();
    const size_t sha2_digest_size = SHA2_256_THREAD::digest_size;
    const size_t hash160_digest_size = RIPEMD160_THREAD::digest_size;
    
    // Determine optimal configuration
    int device;
    cudaGetDevice(&device);
    cudaDeviceProp prop;
    cudaGetDeviceProperties(&prop, device);
    
    const int threads_per_block = 256;
    const int max_blocks_per_sm = 16;
    const int total_blocks = prop.multiProcessorCount * max_blocks_per_sm;
    const uint64_t batch_size = total_blocks * threads_per_block;
    
    // Allocate memory for multiple batches (double buffering)
    const int num_batches = 2; // Double buffering for pipelining
    uint8_t* d_msg;
    uint8_t* d_sha2_digests[num_batches];
    uint8_t* d_hash160_digests[num_batches];
    
    cudaMalloc(reinterpret_cast<void**>(&d_msg), msg_size);
    cudaMemcpy(d_msg, msg.data(), msg_size, cudaMemcpyHostToDevice);
    
    for (int i = 0; i < num_batches; i++) {
        cudaMalloc(reinterpret_cast<void**>(&d_sha2_digests[i]), batch_size * sha2_digest_size);
        cudaMalloc(reinterpret_cast<void**>(&d_hash160_digests[i]), batch_size * hash160_digest_size);
    }
    
    printf("Running Pipelined HASH160 benchmark for %.1f seconds...\n", duration_seconds);
    printf("Message size: %zu bytes (secp256k1 compressed pubkey)\n", msg_size);
    printf("Batch size: %lu parallel HASH160 operations\n", batch_size);
    printf("GPU: %s, SMs: %d, Threads/block: %d, Blocks/grid: %d\n", 
           prop.name, prop.multiProcessorCount, threads_per_block, total_blocks);
    printf("Optimization: Double-buffered pipelining + batch processing\n");
    
    // Warm up
    sha2_batch_kernel<<<total_blocks, threads_per_block>>>(d_sha2_digests[0], d_msg, msg_size, batch_size);
    ripemd160_batch_kernel<<<total_blocks, threads_per_block>>>(d_hash160_digests[0], d_sha2_digests[0], batch_size);
    cudaDeviceSynchronize();
    
    // Benchmark pipelined processing
    cudaStream_t stream1, stream2;
    cudaStreamCreate(&stream1);
    cudaStreamCreate(&stream2);
    
    auto start_time = std::chrono::high_resolution_clock::now();
    auto end_time = start_time + std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::duration<double>(duration_seconds));
    
    uint64_t hash_count = 0;
    int current_batch = 0;
    
    // Start first SHA2 batch
    sha2_batch_kernel<<<total_blocks, threads_per_block, 0, stream1>>>(d_sha2_digests[0], d_msg, msg_size, batch_size);
    
    while (std::chrono::high_resolution_clock::now() < end_time) {
        int next_batch = (current_batch + 1) % num_batches;
        cudaStream_t* current_stream = (current_batch % 2 == 0) ? &stream1 : &stream2;
        cudaStream_t* next_stream = (next_batch % 2 == 0) ? &stream1 : &stream2;
        
        // Start next SHA2 batch while current RIPEMD160 is running
        sha2_batch_kernel<<<total_blocks, threads_per_block, 0, *next_stream>>>(d_sha2_digests[next_batch], d_msg, msg_size, batch_size);
        
        // Process RIPEMD160 for current batch
        ripemd160_batch_kernel<<<total_blocks, threads_per_block, 0, *current_stream>>>(d_hash160_digests[current_batch], d_sha2_digests[current_batch], batch_size);
        
        hash_count += batch_size;
        current_batch = next_batch;
    }
    
    // Process final RIPEMD160 batch
    cudaStream_t* final_stream = (current_batch % 2 == 0) ? &stream1 : &stream2;
    ripemd160_batch_kernel<<<total_blocks, threads_per_block, 0, *final_stream>>>(
        d_hash160_digests[current_batch], d_sha2_digests[current_batch], batch_size);
    hash_count += batch_size;
    
    cudaDeviceSynchronize();
    cudaStreamDestroy(stream1);
    cudaStreamDestroy(stream2);
    
    auto actual_end = std::chrono::high_resolution_clock::now();
    auto actual_duration = std::chrono::duration_cast<std::chrono::microseconds>(actual_end - start_time);
    double actual_seconds = actual_duration.count() / 1000000.0;
    
    double hash160_per_second = hash_count / actual_seconds;
    double mb_per_second = (hash_count * msg_size) / (actual_seconds * 1024 * 1024);
    
    printf("Pipelined HASH160: %.3f seconds, %lu operations, %.2f HASH160/sec, %.2f MB/sec\n", 
           actual_seconds, hash_count, hash160_per_second, mb_per_second);
    
    // Cleanup
    cudaFree(d_msg);
    for (int i = 0; i < num_batches; i++) {
        cudaFree(d_sha2_digests[i]);
        cudaFree(d_hash160_digests[i]);
    }
}

int main([[maybe_unused]] int argc, [[maybe_unused]] char* argv[]) {
    // Use secp256k1 compressed public key size (33 bytes)
    const size_t key_size = 33;
    std::vector<uint8_t> msg(key_size);
    
    // Fill with sample data (simulating a compressed public key)
    for (size_t i = 0; i < key_size; i++) {
        msg[i] = static_cast<uint8_t>(i);
    }
    
    printf("HASH160 Pipelined Optimization Test\n");
    printf("===================================\n");
    
    // Run pipelined benchmark
    benchmark_hash160_pipelined(msg, 10.0);
    
    return 0;
}
