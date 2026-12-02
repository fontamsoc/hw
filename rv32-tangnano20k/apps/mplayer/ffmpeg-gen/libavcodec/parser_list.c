static const FFCodecParser * const parser_list[] = {
    &ff_flac_parser,
#if !defined(MPLAYER_MP3) || MPLAYER_MP3
    &ff_mpegaudio_parser,
#endif
    NULL };
