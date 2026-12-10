//! Reading a WAV file for `oliv transcribe`: uncompressed PCM (16, 24 or 32
//! bit) or 32-bit float, any number of channels (averaged to one), at 16 kHz.
//! Other sample rates are refused rather than resampled, so a file is heard
//! exactly as its samples say.

use oliv_pipeline::audio::MAX_SAMPLES;

use crate::SAMPLE_RATE;

const PCM: u16 = 1;
const FLOAT: u16 = 3;
const EXTENSIBLE: u16 = 0xFFFE;

fn u16_at(bytes: &[u8], at: usize) -> Option<u16> {
    Some(u16::from_le_bytes(bytes.get(at..at + 2)?.try_into().ok()?))
}

fn u32_at(bytes: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_le_bytes(bytes.get(at..at + 4)?.try_into().ok()?))
}

/// The mono 16 kHz samples of a WAV file.
pub fn decode(bytes: &[u8]) -> Result<Vec<f32>, String> {
    if bytes.get(0..4) != Some(b"RIFF") || bytes.get(8..12) != Some(b"WAVE") {
        return Err("not a WAV file".into());
    }
    let mut format = None;
    let mut data = None;
    let mut at = 12;
    while let (Some(id), Some(size)) = (bytes.get(at..at + 4), u32_at(bytes, at + 4)) {
        let start = at + 8;
        // A recorder that could not go back to write the length leaves 0 or
        // all ones: the samples then run to the end of the file.
        let end = match (id, size) {
            (b"data", 0 | u32::MAX) => bytes.len(),
            _ => start.saturating_add(size as usize).min(bytes.len()),
        };
        match id {
            b"fmt " => format = Some(&bytes[start..end]),
            b"data" => {
                data = Some(&bytes[start..end]);
                break;
            }
            _ => {}
        }
        // Chunks are padded to an even length.
        at = end + (end - start) % 2;
    }
    let format = format.ok_or("WAV file has no format chunk")?;
    let data = data.ok_or("WAV file has no audio data")?;
    let field = |at| u16_at(format, at).ok_or("WAV format chunk is too short");
    let (mut tag, channels, bits) = (field(0)?, field(2)? as usize, field(14)?);
    let rate = u32_at(format, 4).ok_or("WAV format chunk is too short")?;
    if tag == EXTENSIBLE {
        // The real format is the first field of the sub-format identifier.
        tag = field(24)?;
    }
    if channels == 0 || channels > 8 {
        return Err(format!("WAV file has {channels} channels"));
    }
    if rate != SAMPLE_RATE {
        return Err(format!(
            "WAV file is {rate} Hz; oliv reads 16000 Hz (convert it first, for example: ffmpeg -i in.wav -ar 16000 -ac 1 out.wav)"
        ));
    }
    let width = match (tag, bits) {
        (PCM, 16) => 2,
        (PCM, 24) => 3,
        (PCM | FLOAT, 32) => 4,
        _ => {
            return Err(format!(
                "WAV encoding (format {tag}, {bits} bit) is not supported; use 16-bit PCM"
            ));
        }
    };
    let frame = width * channels;
    if data.len() / frame > MAX_SAMPLES {
        return Err("the recording is longer than 10 minutes".into());
    }
    let sample = |b: &[u8]| -> f32 {
        match (tag, width) {
            (FLOAT, _) => f32::from_le_bytes([b[0], b[1], b[2], b[3]]),
            (_, 2) => f32::from(i16::from_le_bytes([b[0], b[1]])) / 32768.0,
            (_, 3) => (i32::from_le_bytes([0, b[0], b[1], b[2]]) >> 8) as f32 / 8_388_608.0,
            _ => i32::from_le_bytes([b[0], b[1], b[2], b[3]]) as f32 / 2_147_483_648.0,
        }
    };
    Ok(data
        .chunks_exact(frame)
        .map(|f| f.chunks_exact(width).map(sample).sum::<f32>() / channels as f32)
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wav(tag: u16, channels: u16, rate: u32, bits: u16, data: &[u8]) -> Vec<u8> {
        let mut out = b"RIFF\0\0\0\0WAVEfmt ".to_vec();
        out.extend(16u32.to_le_bytes());
        out.extend(tag.to_le_bytes());
        out.extend(channels.to_le_bytes());
        out.extend(rate.to_le_bytes());
        out.extend((rate * u32::from(channels) * u32::from(bits) / 8).to_le_bytes());
        out.extend((channels * bits / 8).to_le_bytes());
        out.extend(bits.to_le_bytes());
        out.extend(b"data");
        out.extend((data.len() as u32).to_le_bytes());
        out.extend(data);
        out
    }

    fn pcm16(samples: &[i16]) -> Vec<u8> {
        samples.iter().flat_map(|s| s.to_le_bytes()).collect()
    }

    #[test]
    fn what_the_client_records_reads_back_exactly() {
        let samples = [0i16, 1, -1, 16384, i16::MAX, i16::MIN];
        let decoded = decode(&wav(PCM, 1, 16_000, 16, &pcm16(&samples))).unwrap();
        assert_eq!(decoded, crate::dictate::floats(&samples));
    }

    #[test]
    fn channels_are_averaged() {
        let stereo = pcm16(&[16384, 0, -16384, -16384, 100, 300]);
        assert_eq!(
            decode(&wav(PCM, 2, 16_000, 16, &stereo)).unwrap(),
            [0.25, -0.5, 200.0 / 32768.0]
        );
    }

    #[test]
    fn wider_pcm_and_float_samples() {
        let float: Vec<u8> = [0.5f32, -0.25]
            .iter()
            .flat_map(|s| s.to_le_bytes())
            .collect();
        assert_eq!(
            decode(&wav(FLOAT, 1, 16_000, 32, &float)).unwrap(),
            [0.5, -0.25]
        );
        let pcm24 = [0x00, 0x00, 0x40, 0x00, 0x00, 0xC0];
        assert_eq!(
            decode(&wav(PCM, 1, 16_000, 24, &pcm24)).unwrap(),
            [0.5, -0.5]
        );
        let pcm32: Vec<u8> = [i32::MIN, 1 << 30]
            .iter()
            .flat_map(|s| s.to_le_bytes())
            .collect();
        assert_eq!(
            decode(&wav(PCM, 1, 16_000, 32, &pcm32)).unwrap(),
            [-1.0, 0.5]
        );
    }

    #[test]
    fn other_chunks_and_an_unwritten_length_are_read_through() {
        let mut file = b"RIFF\0\0\0\0WAVELIST".to_vec();
        file.extend(3u32.to_le_bytes());
        file.extend(b"abc\0"); // odd length, padded
        let plain = wav(PCM, 1, 16_000, 16, &pcm16(&[1000, -1000]));
        file.extend(&plain[12..]);
        assert_eq!(decode(&file).unwrap().len(), 2);
        // A streamed file: data length never filled in.
        let at = file.len() - 8;
        file[at..at + 4].copy_from_slice(&u32::MAX.to_le_bytes());
        assert_eq!(decode(&file).unwrap().len(), 2);
    }

    #[test]
    fn an_extensible_header_names_its_real_format() {
        let mut file = b"RIFF\0\0\0\0WAVEfmt ".to_vec();
        file.extend(40u32.to_le_bytes());
        file.extend(EXTENSIBLE.to_le_bytes());
        file.extend(1u16.to_le_bytes());
        file.extend(16_000u32.to_le_bytes());
        file.extend(32_000u32.to_le_bytes());
        file.extend(2u16.to_le_bytes());
        file.extend(16u16.to_le_bytes());
        file.extend([22, 0, 16, 0, 4, 0, 0, 0]); // extension size, valid bits, channel mask
        file.extend(PCM.to_le_bytes());
        file.extend([0u8; 14]); // rest of the sub-format identifier
        file.extend(b"data");
        file.extend(4u32.to_le_bytes());
        file.extend(pcm16(&[16384, -16384]));
        assert_eq!(decode(&file).unwrap(), [0.5, -0.5]);
    }

    #[test]
    fn what_cannot_be_read_says_why() {
        let rate = decode(&wav(PCM, 1, 44_100, 16, &[0; 4])).unwrap_err();
        assert!(
            rate.contains("44100 Hz") && rate.contains("ffmpeg"),
            "{rate}"
        );
        assert!(
            decode(&wav(7, 1, 16_000, 8, &[0; 4]))
                .unwrap_err()
                .contains("format 7")
        );
        assert!(decode(&wav(PCM, 0, 16_000, 16, &[])).is_err());
        assert_eq!(
            decode(b"RIFFxxxxWAVE").unwrap_err(),
            "WAV file has no format chunk"
        );
        assert_eq!(decode(b"ID3").unwrap_err(), "not a WAV file");
        assert_eq!(decode(&[]).unwrap_err(), "not a WAV file");
        let cut = wav(PCM, 1, 16_000, 16, &pcm16(&[1, 2, 3]));
        assert_eq!(decode(&cut[..cut.len() - 1]).unwrap().len(), 2);
    }
}
