//! Evaluation only: the window cuts of raw f32le 16 kHz audio on stdin.
use std::io::Read;
fn main() {
    let mut b = Vec::new();
    std::io::stdin().read_to_end(&mut b).unwrap();
    let x: Vec<f32> = b
        .as_chunks::<4>()
        .0
        .iter()
        .map(|c| f32::from_le_bytes(*c))
        .collect();
    println!("{:?}", oliv_openspeech::window::windows(&x));
}
