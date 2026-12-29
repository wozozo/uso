// Compiled as a child module of the pinned mitsume-ggml in a scratch copy.
// One input line per batch: left context followed by Mozc surfaces, tab separated.
use super::*;
use std::io::{self, BufRead};

pub fn run() {
    let dir = Path::new(".uso/models/nano");
    let cfg: ModelConfig = serde_json::from_slice(&std::fs::read(dir.join("config.json")).unwrap()).unwrap();
    let st = SafetensorsFile::open(&dir.join("model.safetensors")).unwrap();
    let vocab = Vocab::load(&dir.join("vocab.json")).unwrap();
    let chars: Vec<String> = serde_json::from_slice(&std::fs::read(dir.join("vocab.json")).unwrap()).unwrap();
    let lm_cfg = cfg.lm.as_ref().unwrap().shared.as_ref().unwrap();
    let mut lm = GgmlCharLM::from_bundle(lm_cfg, "lm.shared.", &st, chars.len() as i32 + 5,
                                         QuantMode::F16, DeviceMode::Cpu, 0).unwrap();
    for line in io::stdin().lock().lines() {
        let line = line.unwrap();
        let mut fields = line.split('\t');
        let ctx = fields.next().unwrap();
        let words: Vec<_> = fields.collect();
        let start = Instant::now();
        let plan = ExactForwardPlan::build(&vocab, ctx, lm.max_context, &words);
        let scores = lm.eval_exact_fwd(&plan).unwrap();
        println!("{}\t{}", start.elapsed().as_secs_f64() * 1000., serde_json::to_string(&scores).unwrap());
    }
}
