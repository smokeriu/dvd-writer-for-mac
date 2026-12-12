#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
NSArray<NSDictionary<NSString *, id> *> *DWMedia(void);
NSString *_Nullable DWEjectMedia(NSString *bsd, uint64_t expectedMediaID);
typedef NS_ENUM(NSInteger, DWRecordStage) {
    DWRecordStageWriting,
    DWRecordStageVerifying,
    DWRecordStageEjecting,
};
NSString *_Nullable DWRecord(NSString *device, NSNumber *mediaID, NSInteger start, NSInteger previousLast,
                             NSData *previousVAT, NSURL *image, NSInteger blocks, BOOL verifySectors,
                             BOOL eject, DWRecordStage *stage, void (^update)(NSString *));
NS_ASSUME_NONNULL_END
