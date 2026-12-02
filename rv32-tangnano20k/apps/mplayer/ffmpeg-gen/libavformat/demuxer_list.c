static const FFInputFormat * const demuxer_list[] = {
    &ff_flac_demuxer,
#if !defined(MPLAYER_MP3) || MPLAYER_MP3
    &ff_mp3_demuxer,
#endif
    &ff_wav_demuxer,
    NULL };
