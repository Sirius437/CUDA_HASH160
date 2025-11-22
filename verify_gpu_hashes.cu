#include <vector>
#include <iomanip>
#include <hash.hpp>
#include <stdio.h>
#include <cstring>
#include "ripemd160.cuh"

// CPU reference implementations
#include "sha256.h"
#include "ripemd160.h"
#include "hash160.h"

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

// GPU SHA2-256 kernel
__global__ void sha2_kernel(uint8_t* digest, const uint8_t* msg, size_t inbuf_len)
{
    if (threadIdx.x == 0) {
        SHA2_256_THREAD hash {};
        hash.reset();
        hash.update(msg, inbuf_len);
        hash.finalize();
        hash.digest(digest, SHA2_256_THREAD::digest_size);
    }
}

// GPU RIPEMD160 kernel
__global__ void ripemd160_kernel(uint8_t* digest, const uint8_t* msg, size_t inbuf_len)
{
    if (threadIdx.x == 0) {
        RIPEMD160_THREAD hash {};
        hash.reset();
        hash.update(msg, inbuf_len);
        hash.finalize();
        hash.digest(digest, RIPEMD160_THREAD::digest_size);
    }
}

// GPU HASH160 kernel
__global__ void hash160_kernel(uint8_t* hash160_digest, const uint8_t* msg, size_t inbuf_len)
{
    if (threadIdx.x == 0) {
        // Step 1: SHA2-256
        SHA2_256_THREAD sha2_hash {};
        uint8_t sha2_digest[SHA2_256_THREAD::digest_size];
        
        sha2_hash.reset();
        sha2_hash.update(msg, inbuf_len);
        sha2_hash.finalize();
        sha2_hash.digest(sha2_digest, SHA2_256_THREAD::digest_size);
        
        // Step 2: RIPEMD160
        RIPEMD160_THREAD ripemd160_hash {};
        
        ripemd160_hash.reset();
        ripemd160_hash.update(sha2_digest, SHA2_256_THREAD::digest_size);
        ripemd160_hash.finalize();
        ripemd160_hash.digest(hash160_digest, RIPEMD160_THREAD::digest_size);
    }
}

void print_hex(const char* label, const uint8_t* data, size_t len) {
    printf("%s: ", label);
    for (size_t i = 0; i < len; i++) {
        printf("%02x", data[i]);
    }
    printf("\n");
}

bool compare_hashes(const uint8_t* hash1, const uint8_t* hash2, size_t len) {
    return memcmp(hash1, hash2, len) == 0;
}

int main() {
    // Test with 33-byte compressed public key
    const size_t key_size = 33;
    std::vector<uint8_t> msg(key_size);
    
    // Fill with sample data (simulating a compressed public key)
    for (size_t i = 0; i < key_size; i++) {
        msg[i] = static_cast<uint8_t>(i);
    }
    
    printf("===========================================\n");
    printf("GPU Hash Verification Test\n");
    printf("===========================================\n");
    printf("Input: 33-byte compressed public key\n");
    print_hex("Input data", msg.data(), key_size);
    printf("\n");
    
    // ========================================
    // Test 1: SHA2-256
    // ========================================
    printf("Test 1: SHA2-256\n");
    printf("----------------------------------------\n");
    
    // CPU reference
    uint8_t cpu_sha2[32];
    SHA256::Hash(msg.data(), key_size, cpu_sha2);
    print_hex("CPU SHA2-256", cpu_sha2, 32);
    
    // GPU computation
    uint8_t* d_msg;
    uint8_t* d_sha2_digest;
    std::vector<uint8_t> gpu_sha2(32);
    
    cudaMalloc(reinterpret_cast<void**>(&d_msg), key_size);
    cudaMalloc(reinterpret_cast<void**>(&d_sha2_digest), 32);
    cudaMemcpy(d_msg, msg.data(), key_size, cudaMemcpyHostToDevice);
    
    sha2_kernel<<<1, 32>>>(d_sha2_digest, d_msg, key_size);
    cudaMemcpy(gpu_sha2.data(), d_sha2_digest, 32, cudaMemcpyDeviceToHost);
    
    print_hex("GPU SHA2-256", gpu_sha2.data(), 32);
    
    if (compare_hashes(cpu_sha2, gpu_sha2.data(), 32)) {
        printf("✓ SHA2-256 VERIFICATION PASSED\n");
    } else {
        printf("✗ SHA2-256 VERIFICATION FAILED\n");
    }
    printf("\n");
    
    cudaFree(d_sha2_digest);
    
    // ========================================
    // Test 2: RIPEMD160
    // ========================================
    printf("Test 2: RIPEMD160\n");
    printf("----------------------------------------\n");
    
    // CPU reference
    uint8_t cpu_ripemd160[20];
    RIPEMD160::Hash(msg.data(), key_size, cpu_ripemd160);
    print_hex("CPU RIPEMD160", cpu_ripemd160, 20);
    
    // GPU computation
    uint8_t* d_ripemd160_digest;
    std::vector<uint8_t> gpu_ripemd160(20);
    
    cudaMalloc(reinterpret_cast<void**>(&d_ripemd160_digest), 20);
    
    ripemd160_kernel<<<1, 32>>>(d_ripemd160_digest, d_msg, key_size);
    cudaMemcpy(gpu_ripemd160.data(), d_ripemd160_digest, 20, cudaMemcpyDeviceToHost);
    
    print_hex("GPU RIPEMD160", gpu_ripemd160.data(), 20);
    
    if (compare_hashes(cpu_ripemd160, gpu_ripemd160.data(), 20)) {
        printf("✓ RIPEMD160 VERIFICATION PASSED\n");
    } else {
        printf("✗ RIPEMD160 VERIFICATION FAILED\n");
    }
    printf("\n");
    
    cudaFree(d_ripemd160_digest);
    
    // ========================================
    // Test 3: HASH160 (SHA2-256 → RIPEMD160)
    // ========================================
    printf("Test 3: HASH160 (SHA2-256 → RIPEMD160)\n");
    printf("----------------------------------------\n");
    
    // CPU reference
    uint8_t cpu_hash160[20];
    Hash160::Compute(msg.data(), key_size, cpu_hash160);
    print_hex("CPU HASH160", cpu_hash160, 20);
    
    // GPU computation
    uint8_t* d_hash160_digest;
    std::vector<uint8_t> gpu_hash160(20);
    
    cudaMalloc(reinterpret_cast<void**>(&d_hash160_digest), 20);
    
    hash160_kernel<<<1, 32>>>(d_hash160_digest, d_msg, key_size);
    cudaMemcpy(gpu_hash160.data(), d_hash160_digest, 20, cudaMemcpyDeviceToHost);
    
    print_hex("GPU HASH160", gpu_hash160.data(), 20);
    
    if (compare_hashes(cpu_hash160, gpu_hash160.data(), 20)) {
        printf("✓ HASH160 VERIFICATION PASSED\n");
    } else {
        printf("✗ HASH160 VERIFICATION FAILED\n");
    }
    printf("\n");
    
    cudaFree(d_hash160_digest);
    cudaFree(d_msg);
    
    // ========================================
    // Summary
    // ========================================
    printf("===========================================\n");
    printf("Verification Summary\n");
    printf("===========================================\n");
    
    bool all_passed = true;
    all_passed &= compare_hashes(cpu_sha2, gpu_sha2.data(), 32);
    all_passed &= compare_hashes(cpu_ripemd160, gpu_ripemd160.data(), 20);
    all_passed &= compare_hashes(cpu_hash160, gpu_hash160.data(), 20);
    
    if (all_passed) {
        printf("✓ ALL TESTS PASSED - GPU implementations are correct!\n");
        return 0;
    } else {
        printf("✗ SOME TESTS FAILED - Please review implementations\n");
        return 1;
    }
}
