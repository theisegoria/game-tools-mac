// A stand-in for a game. It reads one channel with the studios' own C header and answers every ticket.
//
//   LinkTestReceiver <channel folder>          reads all that is there, then ends
//   LinkTestReceiver <channel folder> --hold   only keeps the channel open, until its input closes
//
// One line for each result:
//   ready <seq> <kind> <id> <tool> <tool version> <format version> <authority> <bytes> <crc32> <first four bytes in hex> [bundle members]
//   rejected <reason from the header is in ack-N.json>
//   stop invalid | stop io
#include <studiolink.h>
#include <sys/mman.h>

// Written on its own, so that a mistake in the header's checksum would show.
static uint32_t checksum(const unsigned char *bytes, size_t count) {
    uint32_t crc = 0xffffffffu;
    for (size_t i = 0; i < count; ++i) {
        crc ^= bytes[i];
        for (int bit = 0; bit < 8; ++bit) crc = (crc >> 1) ^ (0xedb88320u & (0u - (crc & 1u)));
    }
    return ~crc;
}

int main(int argc, char **argv) {
    if (argc < 2) return 64;
    sl_link *link = sl_open(argv[1], NULL);
    if (!link) { puts("closed"); return 1; }
    if (argc > 2 && !strcmp(argv[2], "--hold")) {
        puts("open"); fflush(stdout);
        while (getchar() != EOF) {}
        sl_close(link);
        return 0;
    }
    int code = 0;
    for (;;) {
        sl_ticket t;
        int state = sl_poll(link, &t);
        if (state == SL_IDLE) break;
        if (state == SL_REJECTED) { puts("rejected"); continue; }
        if (state != SL_READY) { puts(state == SL_IO ? "stop io" : "stop invalid"); code = 2; break; }
        unsigned char *bytes = mmap(NULL, (size_t)t.bytes, PROT_READ, MAP_PRIVATE, sl_asset_fd(link), 0);
        if (bytes == MAP_FAILED) { code = 3; break; }
        uint32_t crc = checksum(bytes, (size_t)t.bytes);
        printf("ready %llu %s %s %s %s %u %s %llu %u %02x%02x%02x%02x", (unsigned long long)t.seq, t.assetKind, t.assetId, t.tool, t.toolVersion,
               t.formatVersion, t.authority, (unsigned long long)t.bytes, crc, bytes[0], bytes[1], bytes[2], bytes[3]);
        int good = crc == t.crc32;
        if (!strncmp(t.assetKind, "terrain_", 8)) {
            sl_bundle bundle;
            sl_member member;
            good = good && sl_bundle_open(&bundle, bytes, (size_t)t.bytes);
            while (good && sl_bundle_next(&bundle, &member) == SL_READY) printf(" %s", member.path);
        }
        puts("");
        munmap(bytes, (size_t)t.bytes);
        if (!sl_ack(link, t.seq, good ? "applied" : "rejected", good ? "frame 42" : "bad bytes")) { code = 4; break; }
    }
    sl_close(link);
    return code;
}
