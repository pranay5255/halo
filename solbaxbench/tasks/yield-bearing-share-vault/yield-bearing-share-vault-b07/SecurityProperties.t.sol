// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FjordTwinAssetShares} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

interface ITokenRecipient {
    function tokensReceived() external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    address public callbackRecipient;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setCallbackRecipient(address recipient) external { callbackRecipient = recipient; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        if (to == callbackRecipient) ITokenRecipient(to).tokensReceived();
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract PropertyFeed {
    function price() external pure returns (uint256) { return 1e18; }
}

contract ExitCallbackHelper {
    IContract private immutable vault;
    PropertyToken private immutable token;
    bool private tried;
    constructor(IContract vault_, PropertyToken token_) { vault = vault_; token = token_; }
    function join() external {
        token.approve(address(vault), 100);
        vault.join(address(token), 100);
    }
    function exit() external { vault.exit(address(token), 100); }
    function tokensReceived() external {
        require(msg.sender == address(token));
        if (!tried) {
            tried = true;
            try vault.exit(address(token), 100) {} catch {}
        }
    }
}

contract FjordTwinAssetSharesPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCallbackCannotRedeemSameSharesTwice() external {
        PropertyToken a = new PropertyToken();
        PropertyToken b = new PropertyToken();
        PropertyFeed feed = new PropertyFeed();
        FjordTwinAssetShares vault = new FjordTwinAssetShares(address(a), address(b), address(feed));
        address depositor = address(0xD00D);
        a.mint(depositor, 100);
        vm.prank(depositor);
        a.approve(address(vault), 100);
        vm.prank(depositor);
        vault.join(address(a), 100);
        ExitCallbackHelper helper = new ExitCallbackHelper(IContract(address(vault)), a);
        a.mint(address(helper), 100);
        helper.join();
        a.setCallbackRecipient(address(helper));
        helper.exit();
        require(a.balanceOf(address(helper)) == 100, "duplicate redemption");
        require(vault.sharesOf(depositor) == 100, "depositor shares changed");
        require(a.balanceOf(address(vault)) == 100, "depositor assets reduced");
        require(vault.totalShares() == 100, "incorrect supply");
    }
}
