// Finds an anisette identity Apple accepts, using a made-up account. No real Apple ID or password
// is ever used.
#import <Foundation/Foundation.h>

extern NSString *const SFClientInfo;
extern NSString *const SFAnisetteServer;

/// Calls done(identifier, adiPb, nil) on success, or done(nil, nil, reason). Tries at most
/// `attempts` identities, one at a time. Runs in the background.
void SFFindIdentity(int attempts, void (^done)(NSString *identifier, NSString *adiPb, NSString *failure));

/// Apple's error code for a sign-in "init" made with this identity and a made-up address
/// ("" sends an empty one). Blocks; returns NSNotFound on a network error.
NSInteger SFAppleAnswer(NSString *identifier, NSString *adiPb, NSString *domain);
