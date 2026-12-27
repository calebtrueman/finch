// SPDX-License-Identifier: MIT OR Apache-2.0
// Models as files, and what the framework's classes share of them.
#import "CoreMLInternal.h"
#include "engine/model.h"

// A model that was read, and whatever its bytes are in
struct FCMFile {
    std::shared_ptr<const void> owner;
    std::unique_ptr<spec::Model> model;
    std::shared_ptr<const cm::mil::Program> program;     // of a model that Apple compiled
    std::string folder;
    std::map<std::string, std::pair<cm::Bytes, std::shared_ptr<const void>>> blobs;     // in memory
    std::shared_ptr<const cm::mil::Program> milProgram() const;      // of ML Programs only, else none
    cm::Tensor classes() const;                          // the labels, if it is a classifier
};
using FCMFileRef = std::shared_ptr<const FCMFile>;

HIDDEN FCMFileRef FCMOpen(NSURL *url, NSError **error);                                  // a compiled model
HIDDEN FCMFileRef FCMOpenData(NSData *data, NSDictionary<NSURL *, NSData *> *blobs, NSError **error);
HIDDEN NSURL *FCMCompile(NSURL *url, NSError **error);
// The description of a function, or of the default one
HIDDEN MLModelDescription *FCMDescribe(const FCMFile &file, NSString *function, NSError **error);
HIDDEN NSArray *FCMLabels(const cm::Tensor &labels);
HIDDEN NSString *FCMString(const std::string &s);
HIDDEN NSArray<NSNumber *> *FCMShape(const cm::Shape &shape);

@interface MLModelAsset (FinchInternal)
- (FCMFileRef)fcm_file:(NSError **)error;
@end
