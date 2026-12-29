#include <algorithm>
#include <cstring>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <Vision/Vision.h>
#import <NaturalLanguage/NaturalLanguage.h>
#include "llama.h"
#include <vector>
#include <memory>
#include <mutex>

// One worker owns a session. Only the model weights are reused across turns.
struct Session {
    llama_context *ctx = nullptr;
    llama_sampler *sampler = nullptr;
    const llama_vocab *vocab = nullptr;
    std::vector<llama_token> tokens;
    size_t pos = 0;
    ~Session() {
        if (sampler) llama_sampler_free(sampler);
        if (ctx) llama_free(ctx);
    }
};

extern "C" void koe_close(Session *s) { delete s; }

extern "C" Session *koe_open(const char *path, const char *prompt, int *error) {
    *error = -1;
    try {
        static std::once_flag once;
        std::call_once(once, [] { llama_backend_init(); });
        static llama_model *model = nullptr;
        if (!model) {
            auto mp = llama_model_default_params();
            mp.n_gpu_layers = llama_supports_gpu_offload() ? -1 : 0;
            model = llama_model_load_from_file(path, mp);
        }
        if (!model) return nullptr;
        auto s = std::make_unique<Session>();
        s->vocab = llama_model_get_vocab(model);
        s->tokens.resize(1408);
        int n = llama_tokenize(s->vocab, prompt, strlen(prompt), s->tokens.data(), 1408, false, true);
        if (n <= 0) { *error = -2; return nullptr; }
        s->tokens.resize(n);
        auto cp = llama_context_default_params();
        cp.n_ctx = 2048;
        cp.n_batch = cp.n_ubatch = 128;
        cp.n_threads = cp.n_threads_batch = 3;
        s->ctx = llama_init_from_model(model, cp);
        s->sampler = llama_sampler_init_greedy();
        if (!s->ctx || !s->sampler) return nullptr;
        return s.release();
    } catch (...) { return nullptr; }
}

// -2 requests a cancellation check during prompt ingestion, 0 means EOG.
extern "C" int koe_step(Session *s, char *piece, int capacity) {
    try {
        size_t count = std::min<size_t>(128, s->tokens.size() - s->pos);
        if (llama_decode(s->ctx, llama_batch_get_one(s->tokens.data() + s->pos, count))) return -1;
        s->pos += count;
        if (s->pos < s->tokens.size()) return -2;
        auto id = llama_sampler_sample(s->sampler, s->ctx, -1);
        if (llama_vocab_is_eog(s->vocab, id)) return 0;
        s->tokens.push_back(id);
        int n = llama_token_to_piece(s->vocab, id, piece, capacity, 0, false);
        return n > 0 ? n : -1;
    } catch (...) { return -1; }
}

extern "C" char *koe_ocr(const void *bytes, int length, const char *language) {
    @autoreleasepool {
        NSData *data = [NSData dataWithBytesNoCopy:(void *)bytes length:length freeWhenDone:NO];
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithData:data options:@{}];
        VNRecognizeTextRequest *request = [VNRecognizeTextRequest new];
        request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        request.automaticallyDetectsLanguage = YES;
        NSString *locale = [NSString stringWithUTF8String:language];
        if (![locale isEqualToString:@"en-US"] && [[request supportedRecognitionLanguagesAndReturnError:nullptr] containsObject:locale])
            request.recognitionLanguages = @[locale, @"en-US"];
        if (![handler performRequests:@[request] error:nullptr]) return nullptr;
        NSMutableArray *lines = [NSMutableArray array];
        for (VNRecognizedTextObservation *row in request.results) {
            NSString *line = [row topCandidates:1].firstObject.string;
            if (line.length) [lines addObject:line];
        }
        return strdup([lines componentsJoinedByString:@"\n"].UTF8String);
    }
}

extern "C" char *koe_language(const char *text) {
    @autoreleasepool {
        NSString *language = [NLLanguageRecognizer dominantLanguageForString:[NSString stringWithUTF8String:text]];
        return strdup(language.UTF8String ?: "");
    }
}
extern "C" char *koe_japanese_reading(const char *text) {
    @autoreleasepool {
        NSString *source = [NSString stringWithUTF8String:text];
        CFLocaleRef locale = CFLocaleCreate(kCFAllocatorDefault, CFSTR("ja_JP"));
        CFStringTokenizerRef tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault, (__bridge CFStringRef)source,
            CFRangeMake(0, source.length),
            kCFStringTokenizerUnitWord | kCFStringTokenizerAttributeLatinTranscription, locale);
        CFRelease(locale);
        if (!tokenizer) return nullptr;

        NSMutableString *reading = [NSMutableString string];
        NSUInteger end = 0;
        while (CFStringTokenizerAdvanceToNextToken(tokenizer) != kCFStringTokenizerTokenNone) {
            CFRange token = CFStringTokenizerGetCurrentTokenRange(tokenizer);
            NSUInteger start = token.location;
            if (start > end) {
                [reading appendString:[source substringWithRange:NSMakeRange(end, start - end)]];
            } else if (end > 0 && start == end) {
                [reading appendString:@" "];
            }

            NSString *latin = CFBridgingRelease(CFStringTokenizerCopyCurrentTokenAttribute(
                tokenizer, kCFStringTokenizerAttributeLatinTranscription));
            if (latin.length == 0) {
                NSMutableString *kana = [[source substringWithRange:NSMakeRange(start, token.length)] mutableCopy];
                CFStringTransform((__bridge CFMutableStringRef)kana, nullptr, kCFStringTransformHiraganaKatakana, true);
                CFStringTransform((__bridge CFMutableStringRef)kana, nullptr, kCFStringTransformLatinHiragana, true);
                latin = kana;
            }
            [reading appendString:latin];
            end = start + token.length;
        }
        CFRelease(tokenizer);
        if (end < source.length) [reading appendString:[source substringFromIndex:end]];
        return strdup(reading.UTF8String ?: "");
    }
}

extern "C" char *koe_latin_reading(const char *text) {
    @autoreleasepool {
        NSMutableString *reading = [[NSString stringWithUTF8String:text] mutableCopy];
        if (!CFStringTransform((__bridge CFMutableStringRef)reading, nullptr, kCFStringTransformToLatin, false))
            return nullptr;
        return strdup(reading.UTF8String ?: "");
    }
}

extern "C" void koe_free(char *text) { free(text); }
