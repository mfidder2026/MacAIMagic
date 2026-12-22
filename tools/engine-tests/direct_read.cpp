// Checks LLAMA_MOE_CACHE_DIRECT of patches/0002 without a model: chunks of a mapped file copied into Metal's shared
// memory must be the file's bytes, with and without the switch, and with it they must not stay in the page cache.
// It also measures the reading. Usage: direct_read <empty folder> [MB per run]; see tools/engine-tests/run.sh.
#include "ggml-backend.h"
#include "ggml.h"
#include "llama-mmap.h"

#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <string>
#include <vector>

int main(int argc, char ** argv) {
    if (argc < 2) { return 2; }
    const std::string path = std::string(argv[1]) + "/experts.bin";
    const size_t mb   = argc > 2 ? atoi(argv[2]) : 1024;
    const size_t size = mb*1024*1024 + 1234; // not a multiple of a page
    const bool direct = getenv("LLAMA_MOE_CACHE_DIRECT") != nullptr;

    std::vector<uint64_t> block(1 << 20);
    std::mt19937_64 rng(42);
    {   // written past the page cache, so every run starts cold
        int fd = open(path.c_str(), O_RDWR | O_CREAT | O_TRUNC, 0600);
        fcntl(fd, F_NOCACHE, 1);
        for (size_t done = 0; done < size; ) {
            for (auto & v : block) { v = rng(); }
            const size_t n = std::min(size - done, block.size()*8);
            if (write(fd, block.data(), n) != (ssize_t) n) { perror("write"); return 1; }
            done += n;
        }
        fsync(fd);
        close(fd);
    }

    ggml_backend_dev_t dev = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_GPU);
    if (dev == nullptr) { fprintf(stderr, "no GPU\n"); return 1; }
    ggml_backend_t backend = ggml_backend_dev_init(dev, nullptr);
    int failed = 0;
    {
        llama_file file(path.c_str(), "rb");
        llama_mmap map(&file, 0);
        const uint8_t * src = (const uint8_t *) map.addr();

        // experts of an odd size, in a random order, and the last bytes of the file
        const size_t expert = 1794048 + 32;
        std::vector<size_t> order(size/expert);
        for (size_t i = 0; i < order.size(); ++i) { order[i] = i; }
        std::shuffle(order.begin(), order.end(), rng);

        ggml_init_params params = { ggml_tensor_overhead()*4, nullptr, true };
        ggml_context * ctx = ggml_init(params);
        ggml_tensor * bank = ggml_new_tensor_1d(ctx, GGML_TYPE_I8, expert*8 + 777);
        ggml_backend_buffer_t buf = ggml_backend_alloc_ctx_tensors(ctx, backend);

        double seconds = 0;
        size_t bytes = 0;
        std::vector<uint8_t> got(ggml_nbytes(bank)), want(expert);
        int check = open(path.c_str(), O_RDONLY);
        fcntl(check, F_NOCACHE, 1);
        for (size_t i = 0; i + 8 <= order.size(); i += 8) {
            std::vector<llama_tensor_upload> up;
            for (size_t k = 0; k < 8; ++k) { up.push_back({ bank, k*expert, src + order[i + k]*expert, expert }); }
            up.push_back({ bank, 8*expert, src + size - 777, 777 });
            const auto t0 = std::chrono::steady_clock::now();
            llama_upload_parallel(up);
            seconds += std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
            bytes += 8*expert;
            if (i % 64 == 0) {
                ggml_backend_tensor_get(bank, got.data(), 0, got.size());
                for (size_t k = 0; k < 8; ++k) {
                    if (pread(check, want.data(), expert, order[i + k]*expert) != (ssize_t) expert || memcmp(want.data(), got.data() + k*expert, expert) != 0) { failed++; }
                }
                if (pread(check, want.data(), 777, size - 777) != 777 || memcmp(want.data(), got.data() + 8*expert, 777) != 0) { failed++; }
            }
        }
        close(check);

        const size_t page = sysconf(_SC_PAGESIZE);
        std::vector<char> in((size + page - 1)/page);
        mincore((void *) src, size, in.data());
        size_t resident = 0;
        for (char c : in) { resident += c & 1; }
        printf("%s: %.2f GB in %.2f s = %.2f GB/s, %.0f%% of the file in the page cache, past it: %.2f GB, wrong: %d\n",
            direct ? "direct" : "mapped", bytes/1e9, seconds, bytes/1e9/seconds, 100.0*resident/in.size(), llama_direct_bytes()/1e9, failed);
        if (direct && (resident*10 > in.size() || llama_direct_bytes() < bytes)) { failed++; }
        if (!direct && llama_direct_bytes() != 0) { failed++; }

        // where a part of the file was unmapped, the system may put other memory: its own bytes must come over, not the
        // file's. The slot map of the expert cache landed there, and a model wrote only commas (docs/RESEARCH.md section 54).
        const size_t hole = 4*page;
        map.unmap_fragment(0, hole);
        void * other = mmap((void *) src, hole, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE | MAP_FIXED, -1, 0);
        if (other != (void *) src) { perror("mmap"); return 1; }
        memset(other, 0x5a, hole);
        llama_upload_parallel({ { bank, 0, src + 512, 2048 }, { bank, 4096, src + hole, 2048 } });
        ggml_backend_tensor_get(bank, got.data(), 0, got.size());
        const bool own  = std::all_of(got.begin(), got.begin() + 2048, [](uint8_t b) { return b == 0x5a; });
        const bool rest = memcmp(got.data() + 4096, src + hole, 2048) == 0;
        printf("%s: memory in an unmapped part of the file: %s\n", direct ? "direct" : "mapped", own && rest ? "right" : "WRONG");
        if (!own || !rest) { failed++; }
        ggml_backend_buffer_free(buf);
        ggml_free(ctx);
    }
    ggml_backend_free(backend);
    unlink(path.c_str());
    return failed == 0 ? 0 : 1;
}
