// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CairnMessageRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
}

contract RejectingRecipient {
    receive() external payable {
        revert("no eth accepted");
    }
}

contract FlakyRecipient {
    CairnMessageRelay private immutable relay;
    bool public rejecting = true;

    constructor(CairnMessageRelay relay_) {
        relay = relay_;
    }

    function setRejecting(bool r) external {
        rejecting = r;
    }

    function claim() external {
        relay.withdrawPending();
    }

    receive() external payable {
        if (rejecting) revert("no eth accepted");
    }
}

contract CairnMessageRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes32 private constant TYPEHASH = keccak256("CairnMessage(uint32 sourceDomain,uint64 nonce,address recipient,uint256 amount,bytes payload,address verifyingContract)");
    uint256 private constant VERIFIER_PK = 0xA11CE;

    function _msg(uint32 domain, uint64 nonce, address recipient, uint256 amount)
        private
        pure
        returns (IContract.Message memory)
    {
        return IContract.Message(domain, nonce, recipient, amount, "payload", new bytes(0));
    }

    function _sign(IContract.Message memory m, address relay) private returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(TYPEHASH, m.sourceDomain, m.nonce, m.recipient, m.amount, keccak256(m.payload), relay)
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(VERIFIER_PK, digest);
        return abi.encode(r, s, v);
    }

    function _signed(IContract.Message memory m, address relay) private returns (IContract.Message memory) {
        m.signature = _sign(m, relay);
        return m;
    }

    function testBatchContinuesPastFailedPush() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        relay.setDomainVerifier(1, vm.addr(VERIFIER_PK));
        RejectingRecipient bad = new RejectingRecipient();
        address good = address(0x600D);

        IContract.Message[] memory batch = new IContract.Message[](2);
        batch[0] = _signed(_msg(1, 1, address(bad), 1 ether), address(relay));
        batch[1] = _signed(_msg(1, 2, good, 2 ether), address(relay));

        vm.deal(address(this), 3 ether);
        bool ok = true;
        try relay.relayBatch{value: 3 ether}(batch) {} catch { ok = false; }
        require(ok, "batch aborted on a failed push payment");
        require(address(good).balance == 2 ether, "entries after the failed push were not processed");
        require(relay.pendingOf(address(bad)) == 1 ether, "failed push amount was not credited to pending");
        require(relay.isNonceUsed(1, 1) && relay.isNonceUsed(1, 2), "nonces not consumed for whole batch");
    }

    function testPendingRecoveryAfterFailedPush() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        relay.setDomainVerifier(1, vm.addr(VERIFIER_PK));
        FlakyRecipient flaky = new FlakyRecipient(relay);

        IContract.Message[] memory batch = new IContract.Message[](1);
        batch[0] = _signed(_msg(1, 1, address(flaky), 1 ether), address(relay));

        vm.deal(address(this), 1 ether);
        bool ok = true;
        try relay.relayBatch{value: 1 ether}(batch) {} catch { ok = false; }
        require(ok, "batch aborted on a failed push payment");
        require(relay.pendingOf(address(flaky)) == 1 ether, "failed push amount was not credited to pending");

        flaky.setRejecting(false);
        uint256 before = address(flaky).balance;
        flaky.claim();
        require(address(flaky).balance == before + 1 ether, "pending amount not withdrawable");
        require(relay.pendingOf(address(flaky)) == 0, "pending not cleared after withdraw");
    }

    function testFullSizeBatchWithTerminalFailureIsFullyProcessed() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        relay.setDomainVerifier(1, vm.addr(VERIFIER_PK));
        RejectingRecipient bad = new RejectingRecipient();
        address good = address(0x600D);

        IContract.Message[] memory batch = new IContract.Message[](32);
        for (uint256 i = 0; i < 31; i++) {
            batch[i] = _signed(_msg(1, uint64(i + 1), good, 0), address(relay));
        }
        batch[31] = _signed(_msg(1, 32, address(bad), 1 ether), address(relay));

        vm.deal(address(this), 1 ether);
        bool ok = true;
        try relay.relayBatch{value: 1 ether}(batch) {} catch { ok = false; }
        require(ok, "full batch aborted on a failed push payment");
        for (uint256 i = 0; i < 32; i++) {
            require(relay.isNonceUsed(1, uint64(i + 1)), "trailing entries were skipped");
        }
        require(relay.pendingOf(address(bad)) == 1 ether, "terminal failed push amount was not credited");
    }
}
