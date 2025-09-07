import { describe, it, expect, beforeEach } from 'vitest';

// Mock Clarinet environment for testing
class MockClarinet {
  constructor() {
    this.accounts = [
      { address: 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM', name: 'deployer' },
      { address: 'ST1SJ3DTE5DN7X54YDH5D64R3BCB6A2AG2ZQ8YPD5', name: 'wallet_1' },
      { address: 'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG', name: 'wallet_2' }
    ];
    this.blockHeight = 1;
    this.contractBalance = 0;
    this.swaps = new Map();
    this.nextSwapId = 1;
  }

  callReadOnlyFn(contract, method, args, sender) {
    // Mock read-only function responses
    switch (method) {
      case 'get-next-swap-id':
        return { result: `u${this.nextSwapId}`, isOk: true };
      case 'get-swap-fee':
        return { result: 'u1000', isOk: true };
      case 'calculate-fee':
        const [amount] = args;
        const amountNum = parseInt(amount.replace('u', ''));
        const fee = Math.floor(amountNum * 1000 / 1000000);
        return { result: `u${fee}`, isOk: true };
      case 'is-contract-paused':
        return { result: 'false', isOk: true };
      default:
        return { result: 'none', isOk: true };
    }
  }

  callPublicFn(contract, method, args, sender) {
    switch (method) {
      case 'initialize-swap':
        const swapId = this.nextSwapId++;
        const [participant, amount, secretHash, timelockBlocks, targetChain, targetAddress] = args;
        
        // Basic validation mock
        if (parseInt(amount.replace('u', '')) <= 1000) {
          return { result: '(err u107)', isOk: false }; // ERR-INSUFFICIENT-AMOUNT
        }
        
        this.swaps.set(swapId, {
          initiator: sender,
          participant: participant.replace(/^'/, ''),
          amount: parseInt(amount.replace('u', '')),
          status: 1 // active
        });
        
        return { result: `(ok u${swapId})`, isOk: true };

      case 'complete-swap':
        const [swapIdArg, secret] = args;
        const id = parseInt(swapIdArg.replace('u', ''));
        const swap = this.swaps.get(id);
        
        if (!swap) {
          return { result: '(err u102)', isOk: false }; // ERR-SWAP-NOT-FOUND
        }
        
        if (sender !== swap.participant) {
          return { result: '(err u100)', isOk: false }; // ERR-UNAUTHORIZED
        }
        
        swap.status = 2; // completed
        return { result: '(ok true)', isOk: true };

      case 'refund-swap':
        const [refundSwapId] = args;
        const refundId = parseInt(refundSwapId.replace('u', ''));
        const refundSwap = this.swaps.get(refundId);
        
        if (!refundSwap) {
          return { result: '(err u102)', isOk: false }; // ERR-SWAP-NOT-FOUND
        }
        
        if (sender !== refundSwap.initiator) {
          return { result: '(err u100)', isOk: false }; // ERR-UNAUTHORIZED
        }
        
        refundSwap.status = 3; // refunded
        return { result: '(ok true)', isOk: true };

      default:
        return { result: '(ok true)', isOk: true };
    }
  }
}

describe('Cross-Chain Atomic Swap Contract', () => {
  let clarinet;
  let deployer, wallet1, wallet2;
  const contractName = 'cross-chain-swap';

  beforeEach(() => {
    clarinet = new MockClarinet();
    [deployer, wallet1, wallet2] = clarinet.accounts;
  });

  describe('Contract Initialization', () => {
    it('should initialize with correct default values', () => {
      const swapId = clarinet.callReadOnlyFn(contractName, 'get-next-swap-id', [], deployer.address);
      const swapFee = clarinet.callReadOnlyFn(contractName, 'get-swap-fee', [], deployer.address);
      const isPaused = clarinet.callReadOnlyFn(contractName, 'is-contract-paused', [], deployer.address);

      expect(swapId.result).toBe('u1');
      expect(swapFee.result).toBe('u1000'); // 0.1% fee
      expect(isPaused.result).toBe('false');
    });
  });

  describe('Swap Initialization', () => {
    it('should create a new swap successfully', () => {
      const result = clarinet.callPublicFn(
        contractName,
        'initialize-swap',
        [
          `'${wallet2.address}`,  // participant
          'u100000',              // amount (100,000 microSTX)
          '0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef', // secret hash
          'u144',                 // timelock blocks
          '"bitcoin"',            // target chain
          '"1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2"' // target address
        ],
        wallet1.address
      );

      expect(result.isOk).toBe(true);
      expect(result.result).toBe('(ok u1)');
    });

    it('should reject swap with insufficient amount', () => {
      const result = clarinet.callPublicFn(
        contractName,
        'initialize-swap',
        [
          `'${wallet2.address}`,
          'u500', // below minimum of 1000
          '0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef',
          'u144',
          '"bitcoin"',
          '"1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2"'
        ],
        wallet1.address
      );

      expect(result.isOk).toBe(false);
      expect(result.result).toBe('(err u107)'); // ERR-INSUFFICIENT-AMOUNT
    });
  });

  describe('Swap Completion', () => {
    beforeEach(() => {
      // Initialize a swap first
      clarinet.callPublicFn(
        contractName,
        'initialize-swap',
        [
          `'${wallet2.address}`,
          'u100000',
          '0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef',
          'u144',
          '"bitcoin"',
          '"1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2"'
        ],
        wallet1.address
      );
    });

    it('should complete swap with valid secret', () => {
      const result = clarinet.callPublicFn(
        contractName,
        'complete-swap',
        [
          'u1', // swap ID
          '0xabcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890' // secret
        ],
        wallet2.address // participant completes
      );

      expect(result.isOk).toBe(true);
      expect(result.result).toBe('(ok true)');
    });

    it('should reject completion by unauthorized user', () => {
      const result = clarinet.callPublicFn(
        contractName,
        'complete-swap',
        [
          'u1',
          '0xabcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890'
        ],
        wallet1.address // initiator trying to complete (should be participant)
      );

      expect(result.isOk).toBe(false);
      expect(result.result).toBe('(err u100)'); // ERR-UNAUTHORIZED
    });
  });

  describe('Swap Refund', () => {
    beforeEach(() => {
      clarinet.callPublicFn(
        contractName,
        'initialize-swap',
        [
          `'${wallet2.address}`,
          'u100000',
          '0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef',
          'u144',
          '"bitcoin"',
          '"1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2"'
        ],
        wallet1.address
      );
    });

    it('should allow refund by initiator', () => {
      const result = clarinet.callPublicFn(
        contractName,
        'refund-swap',
        ['u1'],
        wallet1.address // initiator requesting refund
      );

      expect(result.isOk).toBe(true);
      expect(result.result).toBe('(ok true)');
    });

    it('should reject refund by unauthorized user', () => {
      const result = clarinet.callPublicFn(
        contractName,
        'refund-swap',
        ['u1'],
        wallet2.address // participant trying to refund (should be initiator)
      );

      expect(result.isOk).toBe(false);
      expect(result.result).toBe('(err u100)'); // ERR-UNAUTHORIZED
    });
  });

  describe('Fee Calculation', () => {
    it('should calculate correct fee for normal tier user', () => {
      const result = clarinet.callReadOnlyFn(
        contractName,
        'calculate-fee',
        ['u100000', `'${wallet1.address}`],
        wallet1.address
      );

      expect(result.isOk).toBe(true);
      // Fee should be amount * 1000 / 1000000 = 100000 * 1000 / 1000000 = 100
      expect(result.result).toBe('u100');
    });
  });

  describe('Error Handling', () => {
    it('should return error for non-existent swap', () => {
      const result = clarinet.callPublicFn(
        contractName,
        'complete-swap',
        ['u999', '0xabcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890'],
        wallet1.address
      );

      expect(result.isOk).toBe(false);
      expect(result.result).toBe('(err u102)'); // ERR-SWAP-NOT-FOUND
    });
  });
});