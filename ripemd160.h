/*
 * RIPEMD160 implementation for Kangacuda
 * Based on public domain implementations
 */

#ifndef RIPEMD160_H
#define RIPEMD160_H

#include <stdint.h>
#include <string.h>

class RIPEMD160 {
public:
    RIPEMD160();
    void Init();
    void Update(const uint8_t* data, size_t len);
    void Final(uint8_t* hash);
    
    // Convenience function for single-shot hashing
    static void Hash(const uint8_t* data, size_t len, uint8_t* hash);
    
private:
    void Transform(const uint8_t* data);
    
    uint32_t state[5];
    uint64_t count;
    uint8_t buffer[64];
};

#endif // RIPEMD160_H
