// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SaffronFeedShareVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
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
    function price() external pure returns (uint256) { return 2e18; }
}

contract SaffronFeedShareVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFractionalFeedConversionCountsInPoolAndSharePricing() external {
        PropertyToken base = new PropertyToken();
        PropertyToken quote = new PropertyToken();
        PropertyFeed feed = new PropertyFeed();
        SaffronFeedShareVault vault = new SaffronFeedShareVault(address(base), address(quote), address(feed));
        base.mint(address(this), 20e18);
        base.approve(address(vault), 20e18);
        vault.join(false, 10e18);
        quote.mint(address(vault), 1e18);
        require(vault.poolValue() == 10e18 + 5e17, "fractional quote value lost");
        uint256 minted = vault.join(false, 10e18);
        uint256 numerator = uint256(10e18) * uint256(10e18);
        uint256 denominator = 10e18 + 5e17;
        require(minted == numerator / denominator, "incorrect proportional shares");
    }

    function testFractionalQuoteDepositIssuesProportionalShares() external {
        PropertyToken base = new PropertyToken();
        PropertyToken quote = new PropertyToken();
        PropertyFeed feed = new PropertyFeed();
        SaffronFeedShareVault vault = new SaffronFeedShareVault(address(base), address(quote), address(feed));
        address participant = address(0xBEEF);
        quote.mint(participant, 3e18);
        vm.prank(participant);
        quote.approve(address(vault), 3e18);
        vm.prank(participant);
        uint256 minted = vault.join(true, 3e18);
        require(minted == 15e17, "conversion rounded before scaling");
        require(vault.sharesOf(participant) == 15e17);
        require(vault.poolValue() == 15e17);
    }
}
