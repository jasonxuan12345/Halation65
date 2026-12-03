#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface LutEngineBridge : NSObject
// S=2, A=0, B=1: same stable values as IdtBaseplateMode.
- (NSInteger)reserveWriteSlot;
- (NSInteger)bakeSlot:(NSInteger)slot mode:(NSInteger)mode whiteBalance:(float)whiteBalance;
- (const void *)bytesForSlot:(NSInteger)slot;
- (uint32_t)checksumForSlot:(NSInteger)slot;
- (void)publishSlot:(NSInteger)slot;
- (void)cancelWrite;
- (NSInteger)acquireReadSlot;
- (void)releaseReadSlot:(NSInteger)slot;
@end
NS_ASSUME_NONNULL_END
