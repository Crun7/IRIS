import Foundation

/// Only the files read by the pinned FluidAudio inference-only adapter.
/// Revisions fix the upstream paths. SHA-256 covers each downloaded file.
extension RecognitionAsset {
    static let senseVoice = coreML(folder:"senseVoice",
        base:"https://huggingface.co/FluidInference/sensevoice-small-coreml/resolve/74bdbe74b2258f25b5400db72f6cbfbef7c74ded/",files:[
            ("SenseVoicePreprocessor.mlmodelc/analytics/coremldata.bin",243,"5bdb0b132e48c7e852ec18eeba7e217b6cb7153e6a939ce76b5ed17242e956dd"),
            ("SenseVoicePreprocessor.mlmodelc/coremldata.bin",330,"e64cc73b2a9b01bad799a23874bc20dba3cf3342c23e3f60012c3e884f682944"),
            ("SenseVoicePreprocessor.mlmodelc/model.mil",15008,"1b9b18be0a35b11165269b1ca071a30af736deb314d8bd82d9540c769137a70e"),
            ("SenseVoicePreprocessor.mlmodelc/weights/weight.bin",3037504,"69c630a115da5e4db36ec41662f0b776c0ef33ec6776d86f8cdaaba022518396"),
            ("SenseVoiceSmall_int8.mlmodelc/analytics/coremldata.bin",243,"ab5e9ee0d49e1f88838f1c2178cbe58a20dac12b50c4da803a75a54c6229845a"),
            ("SenseVoiceSmall_int8.mlmodelc/coremldata.bin",436,"55ef1c194e641418817d7d07f6bfbd8032571e800b81264caba37eb63a95335b"),
            ("SenseVoiceSmall_int8.mlmodelc/model.mil",1134696,"015fe7242a15eeb2fc0ca7f908ca3a09a5826b36e7d7f704803c8bbe60c1a148"),
            ("SenseVoiceSmall_int8.mlmodelc/weights/weight.bin",235373118,"dab122c65d5043cba5b47561d5c1d3a049dd123c662e802d9dbce8fdd0505a38"),
            ("vocab.json",352064,"a2594fc1474e78973149cba8cd1f603ebed8c39c7decb470631f66e70ce58e97"),
        ])

    static let paraformer = coreML(folder:"paraformer",
        base:"https://huggingface.co/FluidInference/paraformer-large-zh-coreml/resolve/9b4faaa06e476f38ab4a6e011a4467629df09059/",files:[
            ("ParaformerCifAlphas.mlmodelc/analytics/coremldata.bin",243,"eab07ffe1555c52bf453304c7440181d05cb813c507f7d2b9dc690f893daee7f"),
            ("ParaformerCifAlphas.mlmodelc/coremldata.bin",358,"1fdc3a31784fdd4ce76d8f6662cc1d5266a4bcb9f8ebff1f7364e4af9b9bfb1b"),
            ("ParaformerCifAlphas.mlmodelc/model.mil",5291,"7d1b26300097a8e9d227528395ecceb789478f89fee98be5679c7c5f8714c673"),
            ("ParaformerCifAlphas.mlmodelc/weights/weight.bin",1575168,"ca67890e3fd418ca1f3a227001ba4f1300d5523b8a49470bf3791eaba836bbee"),
            ("ParaformerDecoder_int8.mlmodelc/analytics/coremldata.bin",243,"544bf35b7e52b54f0a84b9ece9ad6b0416a07a4cc707f5dd67e1f6027b3e1697"),
            ("ParaformerDecoder_int8.mlmodelc/coremldata.bin",370,"744496100b6309842b94410d0ddd1dce65b3da773e308f86da010f86967161d8"),
            ("ParaformerDecoder_int8.mlmodelc/model.mil",309868,"2c2dea30cc84c5669d4baf547eafa2f40274a22fdc1e6732a3cdb2b192389bab"),
            ("ParaformerDecoder_int8.mlmodelc/weights/weight.bin",57440104,"1794d31522563f29357c6fdb5eb61bdb0cfe1cb9c1734265ae0cc5b154f702f6"),
            ("ParaformerEncoder_int8.mlmodelc/analytics/coremldata.bin",243,"2ccb1ebd14f683926c047f44c52097b17ab7264f0d3be7f624a8e321e3770f5d"),
            ("ParaformerEncoder_int8.mlmodelc/coremldata.bin",387,"09cc778f64866a7c25d454816c7da566d96fb7d0a9ea13d070276c9828150e0b"),
            ("ParaformerEncoder_int8.mlmodelc/model.mil",806287,"219bc0334ca64d84b232f7320c900794149b612152b1594739a2e9e9cbccd9a3"),
            ("ParaformerEncoder_int8.mlmodelc/weights/weight.bin",158884352,"e5a808ac41b0beade91c443ad13ee7aa8be85f94318bddc0d515f2334e147bef"),
            ("ParaformerPreprocessor.mlmodelc/analytics/coremldata.bin",243,"5ab78c2dbf08223650a6ebbd3d501e34700b86ddf6e099a4c7a9fe947c1d3412"),
            ("ParaformerPreprocessor.mlmodelc/coremldata.bin",330,"998336618c499cb44a66c39dcee7b37eff07a67e351de07beaf5563c11c7122d"),
            ("ParaformerPreprocessor.mlmodelc/model.mil",15008,"1b9b18be0a35b11165269b1ca071a30af736deb314d8bd82d9540c769137a70e"),
            ("ParaformerPreprocessor.mlmodelc/weights/weight.bin",3037504,"69c630a115da5e4db36ec41662f0b776c0ef33ec6776d86f8cdaaba022518396"),
            ("vocab.json",60058,"14fcd6164b074459896831d6845b1c45d8832dc50c754c8cf4375481125f8ea2"),
        ])

    static let parakeet = coreML(folder:"parakeet",
        base:"https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/resolve/7dd20fe6b1797d35f5e3307e8b1732d9a178edfe/",files:[
            ("Decoder.mlmodelc/analytics/coremldata.bin",243,"4238c4e81ecd0dc94bd7dfbb60f7e2cc824107c1ffe0387b8607b72833dba350"),
            ("Decoder.mlmodelc/coremldata.bin",554,"18647af085d87bd8f3121c8a9b4d4564c1ede038dab63d295b4e745cf2d7fb99"),
            ("Decoder.mlmodelc/metadata.json",3427,"a39e93cd8371b8ded92635c7804fcd0590f0d1dd9415c6d19a0484be073077d9"),
            ("Decoder.mlmodelc/model.mil",13110,"ef2a0a281695398a62fde86ac269c68f73d5b578d7ed3b31f2ba91a2d1ea1f35"),
            ("Decoder.mlmodelc/weights/weight.bin",23604992,"48adf0f0d47c406c8253d4f7fef967436a39da14f5a65e66d5a4b407be355d41"),
            ("Encoder.mlmodelc/analytics/coremldata.bin",243,"42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105"),
            ("Encoder.mlmodelc/coremldata.bin",485,"d48034a167a82e88fc3df64f60af963ab3983538271175b8319e7d5720a0fb86"),
            ("Encoder.mlmodelc/metadata.json",2921,"da24da9cca943fb29d7fa8e376d57fca7cb3aa08ca51b956b0b0e56813f087e9"),
            ("Encoder.mlmodelc/model.mil",959769,"ed7b19156ca29fa7dfd6891deb9fda4b0e8893f68597c985d135736546a43808"),
            ("Encoder.mlmodelc/weights/weight.bin",445187200,"e2020f323703477a5b21d7c2d282c403e371afb5962e79877e3033e73ba6f421"),
            ("JointDecisionv3.mlmodelc/analytics/coremldata.bin",243,"26def4bf73dd56d29dee21c8ef97cb8969e62f6120ed1adc91e46828e2737b6c"),
            ("JointDecisionv3.mlmodelc/coremldata.bin",521,"f5fc08b741400f0088492c9e839418b1e18522f19cba28d361dd030c5f398342"),
            ("JointDecisionv3.mlmodelc/metadata.json",3453,"d9307211b9a37e0f0ac260c7660b1571a3de25841035cfdf9b58fd40425f890f"),
            ("JointDecisionv3.mlmodelc/model.mil",11775,"be60732943389a047175111a83f8839f3eb39d4803adafa828a0871b2f39818d"),
            ("JointDecisionv3.mlmodelc/weights/weight.bin",12642764,"4e0e63d840032f7f07ddb1d64446051166281e5491bf22da8a945c41f6eedb3e"),
            ("Preprocessor.mlmodelc/analytics/coremldata.bin",243,"c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
            ("Preprocessor.mlmodelc/coremldata.bin",486,"dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
            ("Preprocessor.mlmodelc/metadata.json",2841,"2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
            ("Preprocessor.mlmodelc/model.mil",28181,"4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
            ("Preprocessor.mlmodelc/weights/weight.bin",491072,"129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
            ("parakeet_vocab.json",151122,"7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
        ])

    private static func coreML(folder:String,base:String,files:[(String,Int64,String)]) -> [RecognitionAsset] {
        files.map { path, bytes, hash in
            .init(file:folder+"/"+path,bytes:bytes,sha256:hash,url:URL(string:base+path+"?download=true")!)
        }
    }
}
