// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SycamoreVoucherBatch} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract MockBatchToken {
    string public constant name = "Mock";
    string public constant symbol = "MOCK";
    uint8 public constant decimals = 18;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public failTransfer;
    bool public failTransferFrom;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setFailTransfer(bool value) external {
        failTransfer = value;
    }

    function setFailTransferFrom(bool value) external {
        failTransferFrom = value;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfer) return false;
        require(balanceOf[msg.sender] >= amount, "bal");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransferFrom) return false;
        require(balanceOf[from] >= amount, "bal");
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "allow");
        allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract SycamoreVoucherBatchFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ISSUER_KEY = 0xA11CE;

    event BatchEntryClaimed(address indexed recipient, uint256 amount, uint256 nonce);

    function _deploy(uint256 cap) internal returns (MockBatchToken token, SycamoreVoucherBatch batch) {
        token = new MockBatchToken();
        batch = new SycamoreVoucherBatch(address(token), vm.addr(ISSUER_KEY), cap);
    }

    function _sign(
        SycamoreVoucherBatch batch,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) internal returns (bytes memory) {
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(batch), recipient, amount, nonce, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ISSUER_KEY, ethSigned);
        return abi.encodePacked(r, s, v);
    }

    function testMetadataAndFunding() external {
        (MockBatchToken token, SycamoreVoucherBatch batch) = _deploy(500 ether);
        token.mint(address(this), 200 ether);
        token.approve(address(batch), 200 ether);
        batch.fund(120 ether);

        require(batch.token() == address(token));
        require(batch.issuer() == vm.addr(ISSUER_KEY));
        require(batch.allocationCap() == 500 ether);
        require(batch.totalClaimed() == 0);
        require(batch.nextNonce(address(0xBEEF)) == 0);
        require(token.balanceOf(address(batch)) == 120 ether);
    }

    function testBatchClaimPaysSeveralRecipientsAndEmits() external {
        (MockBatchToken token, SycamoreVoucherBatch batch) = _deploy(500 ether);
        token.mint(address(this), 300 ether);
        token.approve(address(batch), 300 ether);
        batch.fund(300 ether);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0xBEEF);
        recipients[1] = address(0xCAFE);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 30 ether;
        amounts[1] = 20 ether;

        uint256[] memory nonces = new uint256[](2);
        nonces[0] = 0;
        nonces[1] = 0;

        uint256[] memory deadlines = new uint256[](2);
        deadlines[0] = block.timestamp + 1 days;
        deadlines[1] = block.timestamp + 1 days;

        bytes[] memory signatures = new bytes[](2);
        signatures[0] = _sign(batch, recipients[0], amounts[0], nonces[0], deadlines[0]);
        signatures[1] = _sign(batch, recipients[1], amounts[1], nonces[1], deadlines[1]);

        vm.expectEmit(true, false, false, true, address(batch));
        emit BatchEntryClaimed(recipients[0], amounts[0], nonces[0]);
        vm.expectEmit(true, false, false, true, address(batch));
        emit BatchEntryClaimed(recipients[1], amounts[1], nonces[1]);
        batch.claimBatch(recipients, amounts, nonces, deadlines, signatures);

        require(token.balanceOf(recipients[0]) == 30 ether);
        require(token.balanceOf(recipients[1]) == 20 ether);
        require(batch.totalClaimed() == 50 ether);
        require(batch.nextNonce(recipients[0]) == 1);
        require(batch.nextNonce(recipients[1]) == 1);
    }

    function testAnyCallerCanSubmitValidBatch() external {
        (MockBatchToken token, SycamoreVoucherBatch batch) = _deploy(200 ether);
        token.mint(address(this), 200 ether);
        token.approve(address(batch), 200 ether);
        batch.fund(100 ether);

        address recipient = address(0x1234);
        address relayer = address(0x9999);
        address[] memory recipients = new address[](1);
        recipients[0] = recipient;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 10 ether;
        uint256[] memory nonces = new uint256[](1);
        nonces[0] = 0;
        uint256[] memory deadlines = new uint256[](1);
        deadlines[0] = block.timestamp + 2 days;
        bytes[] memory signatures = new bytes[](1);
        signatures[0] = _sign(batch, recipient, 10 ether, 0, deadlines[0]);

        vm.prank(relayer);
        batch.claimBatch(recipients, amounts, nonces, deadlines, signatures);

        require(token.balanceOf(recipient) == 10 ether);
        require(batch.nextNonce(recipient) == 1);
    }

    function testLengthMismatchReverts() external {
        (, SycamoreVoucherBatch batch) = _deploy(100 ether);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0xBEEF);
        recipients[1] = address(0xCAFE);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1 ether;
        uint256[] memory nonces = new uint256[](2);
        uint256[] memory deadlines = new uint256[](2);
        bytes[] memory signatures = new bytes[](2);

        try batch.claimBatch(recipients, amounts, nonces, deadlines, signatures) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector))
            );
        }
    }

    function testExpiredEntryReverts() external {
        (MockBatchToken token, SycamoreVoucherBatch batch) = _deploy(100 ether);
        token.mint(address(this), 100 ether);
        token.approve(address(batch), 100 ether);
        batch.fund(50 ether);

        address recipient = address(0xBEEF);
        address[] memory recipients = new address[](1);
        recipients[0] = recipient;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 5 ether;
        uint256[] memory nonces = new uint256[](1);
        nonces[0] = 0;
        uint256[] memory deadlines = new uint256[](1);
        deadlines[0] = block.timestamp + 10;
        bytes[] memory signatures = new bytes[](1);
        signatures[0] = _sign(batch, recipient, 5 ether, 0, deadlines[0]);

        vm.warp(block.timestamp + 11);
        try batch.claimBatch(recipients, amounts, nonces, deadlines, signatures) {
            revert("expected Expired");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)));
        }
        require(batch.nextNonce(recipient) == 0);
    }

    function testWrongSignerReverts() external {
        (MockBatchToken token, SycamoreVoucherBatch batch) = _deploy(100 ether);
        token.mint(address(this), 100 ether);
        token.approve(address(batch), 100 ether);
        batch.fund(50 ether);

        address recipient = address(0xABCD);
        address[] memory recipients = new address[](1);
        recipients[0] = recipient;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 7 ether;
        uint256[] memory nonces = new uint256[](1);
        nonces[0] = 0;
        uint256[] memory deadlines = new uint256[](1);
        deadlines[0] = block.timestamp + 1 days;

        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(batch), recipient, 7 ether, 0, deadlines[0])
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0xBAD, ethSigned);
        bytes[] memory signatures = new bytes[](1);
        signatures[0] = abi.encodePacked(r, s, v);

        try batch.claimBatch(recipients, amounts, nonces, deadlines, signatures) {
            revert("expected InvalidSignature");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector))
            );
        }
    }

    function testAllocationCapReverts() external {
        (MockBatchToken token, SycamoreVoucherBatch batch) = _deploy(15 ether);
        token.mint(address(this), 100 ether);
        token.approve(address(batch), 100 ether);
        batch.fund(100 ether);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0x1);
        recipients[1] = address(0x2);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 10 ether;
        amounts[1] = 8 ether;
        uint256[] memory nonces = new uint256[](2);
        uint256[] memory deadlines = new uint256[](2);
        deadlines[0] = block.timestamp + 1 days;
        deadlines[1] = block.timestamp + 1 days;
        bytes[] memory signatures = new bytes[](2);
        signatures[0] = _sign(batch, recipients[0], amounts[0], 0, deadlines[0]);
        signatures[1] = _sign(batch, recipients[1], amounts[1], 0, deadlines[1]);

        try batch.claimBatch(recipients, amounts, nonces, deadlines, signatures) {
            revert("expected AllocationExceeded");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AllocationExceeded.selector))
            );
        }
    }

    function testFundAndTransferFailuresRevert() external {
        (MockBatchToken token, SycamoreVoucherBatch batch) = _deploy(100 ether);
        token.mint(address(this), 100 ether);
        token.approve(address(batch), 100 ether);
        token.setFailTransferFrom(true);
        try batch.fund(10 ether) {
            revert("expected TokenTransferFailed on fund");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TokenTransferFailed.selector))
            );
        }

        token.setFailTransferFrom(false);
        batch.fund(20 ether);
        token.setFailTransfer(true);

        address recipient = address(0xB0B);
        address[] memory recipients = new address[](1);
        recipients[0] = recipient;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 3 ether;
        uint256[] memory nonces = new uint256[](1);
        nonces[0] = 0;
        uint256[] memory deadlines = new uint256[](1);
        deadlines[0] = block.timestamp + 1 days;
        bytes[] memory signatures = new bytes[](1);
        signatures[0] = _sign(batch, recipient, 3 ether, 0, deadlines[0]);

        try batch.claimBatch(recipients, amounts, nonces, deadlines, signatures) {
            revert("expected TokenTransferFailed on payout");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TokenTransferFailed.selector))
            );
        }
    }
}
