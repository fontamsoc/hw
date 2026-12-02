static const FFCodec * const codec_list[] = {
    &ff_flac_decoder,
#if !defined(MPLAYER_MP3) || MPLAYER_MP3
    &ff_mp3_decoder,
#endif
    &ff_pcm_s16le_decoder,
    &ff_pcm_s24le_decoder,
    &ff_pcm_s32le_decoder,
    NULL };
